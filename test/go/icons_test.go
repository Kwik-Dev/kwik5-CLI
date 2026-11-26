package gotest

import (
	"encoding/json"
	"path/filepath"
	"strings"
	"testing"

	lua "github.com/yuin/gopher-lua"
)

// iconCatalog is the JSON the Lua lib returns for `kwik icon list --json`.
type iconCatalog struct {
	Master       struct{ Width, Height int } `json:"master"`
	SplashMaster int                         `json:"splashMaster"`
	SafeZone     int                         `json:"safeZone"`
	Defaults     []string                    `json:"defaults"`
	Targets      []struct {
		Name    string `json:"name"`
		Outputs int    `json:"outputs"`
		Files   []struct {
			File     string `json:"file"`
			Size     int    `json:"size"`
			Height   int    `json:"height"`
			SafeZone int    `json:"safeZone"`
		} `json:"files"`
	} `json:"targets"`
}

func runLuaJSON(t *testing.T, L *lua.LState, src string, out any) {
	t.Helper()
	if err := L.DoString(src); err != nil {
		t.Fatalf("lua error: %v", err)
	}
	raw := lua.LVAsString(L.Get(-1))
	if err := json.Unmarshal([]byte(raw), out); err != nil {
		t.Fatalf("decode %q: %v", raw, err)
	}
}

// TestIconCatalog pins the target matrix (SPEC.md §29.3). These numbers come
// from the template's Photoshop/icon sample set and the distribution doc; a
// silent change to one of them ships an icon the store rejects.
func TestIconCatalog(t *testing.T) {
	L := newLuaState(t)
	var cat iconCatalog
	runLuaJSON(t, L, `return kwik.json_encode(require("lib.icons").catalog())`, &cat)

	if cat.Master.Width != 1024 || cat.Master.Height != 1024 {
		t.Errorf("master is %v, want 1024x1024", cat.Master)
	}
	if cat.SplashMaster != 1536 {
		t.Errorf("splash master is %d, want 1536", cat.SplashMaster)
	}
	if cat.SafeZone != 66 {
		t.Errorf("safe zone is %d, want 66", cat.SafeZone)
	}
	if len(cat.Defaults) != 5 {
		t.Errorf("defaults = %v, want the five non-store targets", cat.Defaults)
	}

	byName := map[string]int{}
	paths := map[string]bool{}
	for _, target := range cat.Targets {
		byName[target.Name] = target.Outputs
		if target.Outputs != len(target.Files) {
			t.Errorf("%s: outputs=%d files=%d", target.Name, target.Outputs, len(target.Files))
		}
		for _, f := range target.Files {
			if paths[f.File] {
				t.Errorf("duplicate output path %q", f.File)
			}
			paths[f.File] = true
			if target.Name == "android" && f.SafeZone != 0 && f.SafeZone != 66 {
				t.Errorf("%s: safeZone %d, want 66", f.File, f.SafeZone)
			}
		}
	}

	want := map[string]int{
		"ios": 11, "android": 10, "launch": 3, "splash": 1, "desktop": 20, "store": 3,
	}
	for name, n := range want {
		if byName[name] != n {
			t.Errorf("%s: %d outputs, want %d", name, byName[name], n)
		}
	}
}

// TestIconPlan pins the plan's policy: iOS icons are opaque, the adaptive
// foreground keeps the safe zone, and the same options always produce the same
// outputs (the manifest is a contract, not a suggestion).
func TestIconPlan(t *testing.T) {
	L := newLuaState(t)
	src := `
		local icons = require("lib.icons")
		local opts = icons.normalize_options({ background = "#112233" })
		local targets = icons.parse_targets({ "ios,android" })
		local a = icons.build("art.png", opts, icons.plan(opts, targets))
		local b = icons.build("art.png", opts, icons.plan(opts, targets))
		a.created, b.created = nil, nil
		return kwik.json_encode({
			same = kwik.json_encode(a) == kwik.json_encode(b),
			outputs = #a.outputs,
			opaque = (function()
				for _, o in ipairs(a.outputs) do
					if o.path:match("^ios/Icon%-%d+%.png$") and (o.alpha or not o.flatten) then
						return false
					end
				end
				return true
			end)(),
			safe = (function()
				for _, o in ipairs(a.outputs) do
					if o.role == "foreground" and o.safeZone ~= 66 then return false end
				end
				return true
			end)(),
			xml = (function()
				for _, o in ipairs(a.outputs) do
					if o.path == "android/values/values.xml" then
						return o.content:find("#112233", 1, true) ~= nil
					end
				end
				return false
			end)(),
		})
	`
	var got struct {
		Same    bool
		Outputs int
		Opaque  bool
		Safe    bool
		XML     bool
	}
	runLuaJSON(t, L, src, &got)

	if !got.Same {
		t.Error("the same options produced different manifests")
	}
	// 11 iOS (10 png + Contents.json) + 10 Android images + 2 Android xml
	if got.Outputs != 23 {
		t.Errorf("outputs = %d, want 23", got.Outputs)
	}
	if !got.Opaque {
		t.Error("an iOS icon is not flattened/opaque")
	}
	if !got.Safe {
		t.Error("an adaptive foreground has no safe zone")
	}
	if !got.XML {
		t.Error("values.xml does not carry the requested background colour")
	}
}

// TestImageInfoAlpha covers the one host addition §29.6 needs: the App Store
// alpha rule is checked natively, so image.info must report transparency.
func TestImageInfoAlpha(t *testing.T) {
	dir := t.TempDir()
	opaque := filepath.Join(dir, "opaque.png")
	translucent := filepath.Join(dir, "alpha.png")

	L := newLuaState(t)
	src := `
		local icons = require("lib.icons") -- keep the module loaded; unrelated
		assert(icons.MASTER == 1024)
		assert(kwik.image.write(` + luaQuote(opaque) + `, { width = 8, height = 8, color = "#3366cc" }))
		assert(kwik.image.write(` + luaQuote(translucent) + `,
			{ width = 8, height = 8, color = { r = 1, g = 0, b = 0, a = 0.5 } }))
		return kwik.json_encode({
			opaque = kwik.image.info(` + luaQuote(opaque) + `, { colours = false }),
			alpha = kwik.image.info(` + luaQuote(translucent) + `, { colours = false }),
		})
	`
	var got struct {
		Opaque struct {
			Width, Height int
			Alpha         bool
		}
		Alpha struct{ Alpha bool }
	}
	runLuaJSON(t, L, src, &got)

	if got.Opaque.Width != 8 || got.Opaque.Height != 8 {
		t.Errorf("opaque size = %dx%d", got.Opaque.Width, got.Opaque.Height)
	}
	if got.Opaque.Alpha {
		t.Error("an opaque PNG reported an alpha channel")
	}
	if !got.Alpha.Alpha {
		t.Error("a translucent PNG did not report an alpha channel")
	}
}

// TestIconCheckNative builds a tree whose only defect is a wrong size and one
// that adds an alpha channel to the iOS marketing icon; `check` must name both
// (SPEC.md §29.5) without Python.
func TestIconCheckNative(t *testing.T) {
	dir := t.TempDir()
	L := newLuaState(t)
	src := `
		local icons = require("lib.icons")
		local opts = icons.normalize_options({ background = "#112233" })
		local doc = icons.build("art.png", opts, icons.plan(opts, icons.parse_targets({ "ios" })))
		local dir = ` + luaQuote(dir) + `
		kwik.fs.write(dir .. "/icons.json", kwik.json_encode(doc))
		kwik.fs.write(dir .. "/icon.psd", "PSD")
		for _, o in ipairs(doc.outputs) do
			if o.role == "icon" then
				kwik.image.write(dir .. "/" .. o.path,
					{ width = o.width, height = o.height, color = o.flatten or "#ffffff" })
			else
				kwik.fs.write(dir .. "/" .. o.path, o.content or "")
			end
		end
		-- break two of them
		kwik.image.write(dir .. "/ios/Icon-40.png", { width = 16, height = 16, color = "#ffffff" })
		kwik.image.write(dir .. "/ios/Icon-1024.png",
			{ width = 1024, height = 1024, color = { r = 1, g = 1, b = 1, a = 0.5 } })

		local findings = icons.check(dir, doc)
		local codes = {}
		for _, f in ipairs(findings) do codes[#codes + 1] = f.code .. " " .. f.path end
		table.sort(codes)
		return kwik.json_encode(codes)
	`
	var codes []string
	runLuaJSON(t, L, src, &codes)

	if len(codes) != 2 {
		t.Fatalf("findings = %v, want exactly size + alpha", codes)
	}
	if codes[0] != "alpha ios/Icon-1024.png" || codes[1] != "size ios/Icon-40.png" {
		t.Errorf("findings = %v", codes)
	}
}

func luaQuote(s string) string {
	s = strings.ReplaceAll(filepath.ToSlash(s), `\`, `\\`)
	return `"` + strings.ReplaceAll(s, `"`, `\"`) + `"`
}
