package host

// host/tui.go — the terminal surface for `kwik tui` (docs/TUI-PLAN.md §6).
//
// Lua owns the state machine: it is handed an event and returns (state, frame).
// This file owns the two things Lua cannot do — a terminal and a clock — and
// deliberately contains no knowledge of steps, books or credits.
//
// Two modes, one reducer:
//   headless    feed a scripted key list, collect the frames, return them as
//               tables so a spec can assert on them (no TTY needed)
//   interactive bubbletea drives the same reducer with real key presses
//
// The frame contract is lib.tui.frame: { title, subtitle, body[], list[], footer,
// prompt, quit }.

import (
	"fmt"
	"os"
	"strings"

	tea "github.com/charmbracelet/bubbletea"
	xterm "github.com/charmbracelet/x/term"
	lua "github.com/yuin/gopher-lua"
)

// lastSize is the most recent size the terminal reported. bubbletea sends it as a
// WindowSizeMsg, which is the only reliable source once a program is running; before
// the first message (or outside a program) the size is asked of the terminal itself.
var lastSize = struct{ w, h int }{}

// tuiResult is what `kwik.tui.run` returns to Lua.
type tuiResult struct {
	frames []*lua.LTable
	state  lua.LValue
	quit   bool
}

// call2 calls a Lua function that returns (a, b) and pops its results.
func call2(L *lua.LState, fn *lua.LFunction, args ...lua.LValue) (lua.LValue, lua.LValue, error) {
	if err := L.CallByParam(lua.P{Fn: fn, NRet: 2, Protect: true}, args...); err != nil {
		return nil, nil, err
	}
	b := L.Get(-1)
	a := L.Get(-2)
	L.Pop(2)
	return a, b, nil
}

func frameLines(frame *lua.LTable) []string {
	var lines []string
	text := func(key string) string {
		return lua.LVAsString(frame.RawGetString(key))
	}
	title, sub := text("title"), text("subtitle")
	if title != "" {
		lines = append(lines, title)
	}
	if sub != "" {
		lines = append(lines, "  "+sub)
	}
	if len(lines) > 0 {
		lines = append(lines, "")
	}
	if body, ok := frame.RawGetString("body").(*lua.LTable); ok {
		body.ForEach(func(_ lua.LValue, item lua.LValue) {
			switch v := item.(type) {
			case lua.LString:
				lines = append(lines, "  "+string(v))
			case *lua.LTable:
				style := lua.LVAsString(v.RawGetString("style"))
				line := lua.LVAsString(v.RawGetString("text"))
				marker := "  "
				switch style {
				case "ok":
					marker = "  ✓ "
				case "error":
					marker = "  ✗ "
				case "warn":
					marker = "  ! "
				case "muted":
					marker = "    "
				}
				lines = append(lines, marker+line)
			}
		})
	}
	if footer := text("footer"); footer != "" {
		lines = append(lines, "", "  "+footer)
	}
	return lines
}

func luaStringList(value lua.LValue) []string {
	tbl, ok := value.(*lua.LTable)
	if !ok {
		return nil
	}
	var out []string
	tbl.ForEach(func(_ lua.LValue, item lua.LValue) {
		out = append(out, lua.LVAsString(item))
	})
	return out
}

// teaModel is the interactive half: the same reduce call, driven by key presses.
type teaModel struct {
	L      *lua.LState
	reduce *lua.LFunction
	state  lua.LValue
	frame  *lua.LTable
	quit   bool
	err    error
}

func (m teaModel) Init() tea.Cmd { return nil }

func (m teaModel) Update(msg tea.Msg) (tea.Model, tea.Cmd) {
	switch msg := msg.(type) {
	case tea.WindowSizeMsg:
		// A resize does not change the step; it only changes how much room the
		// renderer has. Recorded so a frame can carry it.
		lastSize.w, lastSize.h = msg.Width, msg.Height
		if m.frame != nil {
			m.frame.RawSetString("width", lua.LNumber(msg.Width))
			m.frame.RawSetString("height", lua.LNumber(msg.Height))
		}
		return m, nil

	case tea.KeyMsg:
		key := msg.String()
		switch key {
		case "ctrl+c":
			m.quit = true
			return m, tea.Quit
		case "enter":
			key = "enter"
		case "esc":
			key = "esc"
		}
		event := m.L.NewTable()
		event.RawSetString("type", lua.LString("key"))
		event.RawSetString("key", lua.LString(key))

		next, frame, err := call2(m.L, m.reduce, m.state, event)
		if err != nil {
			m.err = err
			return m, tea.Quit
		}
		m.state = next
		m.frame = frame.(*lua.LTable)
		if lua.LVAsBool(m.frame.RawGetString("quit")) {
			m.quit = true
			return m, tea.Quit
		}
		return m, nil
	}
	return m, nil
}

func (m teaModel) View() string {
	if m.err != nil {
		return "kwik: " + m.err.Error() + "\n"
	}
	if m.frame == nil {
		return ""
	}
	return strings.Join(frameLines(m.frame), "\n") + "\n"
}

// tuiRunFn implements kwik.tui.run(screens, opts).
//
//	screens = { init = function(opts) -> state, reduce = function(state, event) -> state, frame }
//	opts    = { headless = bool, keys = {"j", ...}, width, height, screen }
func tuiRunFn(L *lua.LState) int {
	screens := L.CheckTable(1)
	opts := optionalTable(L, 2)

	initFn, ok := screens.RawGetString("init").(*lua.LFunction)
	if !ok {
		return fail(L, "kwik.tui.run: screens.init must be a function")
	}
	reduceFn, ok := screens.RawGetString("reduce").(*lua.LFunction)
	if !ok {
		return fail(L, "kwik.tui.run: screens.reduce must be a function")
	}

	state, _, err := call2(L, initFn, opts)
	if err != nil {
		return fail(L, "kwik.tui.run: init failed: %v", err)
	}

	result := tuiResult{state: state}
	headless := lua.LVAsBool(opts.RawGetString("headless"))

	if headless {
		for _, key := range luaStringList(opts.RawGetString("keys")) {
			event := L.NewTable()
			event.RawSetString("type", lua.LString("key"))
			event.RawSetString("key", lua.LString(key))

			next, frame, err := call2(L, reduceFn, result.state, event)
			if err != nil {
				return fail(L, "kwik.tui.run: reduce failed: %v", err)
			}
			frameTable, isTable := frame.(*lua.LTable)
			if !isTable {
				return fail(L, "kwik.tui.run: reduce must return a frame table")
			}
			result.state = next
			result.frames = append(result.frames, frameTable)
			if lua.LVAsBool(frameTable.RawGetString("quit")) {
				result.quit = true
				break
			}
		}
	} else {
		// Paint immediately: without this the first screen is blank until the first
		// key press, because View() renders m.frame and nothing has produced one yet.
		tick := L.NewTable()
		tick.RawSetString("type", lua.LString("tick"))
		firstState, firstFrame, err := call2(L, reduceFn, result.state, tick)
		if err != nil {
			return fail(L, "kwik.tui.run: initial frame failed: %v", err)
		}
		frameTable, isTable := firstFrame.(*lua.LTable)
		if !isTable {
			return fail(L, "kwik.tui.run: reduce must return a frame table")
		}
		model := teaModel{L: L, reduce: reduceFn, state: firstState, frame: frameTable}
		final, err := tea.NewProgram(model, tea.WithAltScreen()).Run()
		if err != nil {
			return fail(L, "kwik.tui.run: %v", err)
		}
		if m, isModel := final.(teaModel); isModel {
			result.state = m.state
			result.quit = m.quit
			if m.frame != nil {
				result.frames = append(result.frames, m.frame)
			}
		}
	}

	out := L.NewTable()
	frames := L.NewTable()
	for i, frame := range result.frames {
		frames.RawSetInt(i, frame)
	}
	out.RawSetString("frames", frames)
	out.RawSetString("quit", lua.LBool(result.quit))
	out.RawSetString("state", result.state)
	L.Push(out)
	return 1
}

func terminalSize(L *lua.LState) int {
	// A running program has already told us; otherwise ask the terminal, and only
	// then fall back. A hardcoded 80x24 was wrong on every wide terminal.
	w, h := lastSize.w, lastSize.h
	if w <= 0 || h <= 0 {
		if tw, th, err := xterm.GetSize(os.Stdout.Fd()); err == nil && tw > 0 && th > 0 {
			w, h = tw, th
		}
	}
	if w <= 0 || h <= 0 {
		w, h = 80, 24
	}
	tbl := L.NewTable()
	tbl.RawSetString("w", lua.LNumber(w))
	tbl.RawSetString("h", lua.LNumber(h))
	L.Push(tbl)
	return 1
}

var _ = fmt.Sprintf
