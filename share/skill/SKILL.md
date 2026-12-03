---
name: kwik5
description: Kwik 5 cloud rendering and the kwik CLI — turn a scene into page art, narration, music or a video clip, price a job in credits, and build and run a Solar2D book. Use when a task involves Kwik Cloud credits, cast_render, tts_speak, music_bed, video_clip, cast_train, a licence key, or the kwik command.
---

# Kwik 5 — cloud rendering for a picture book

Kwik Cloud renders page art, narration and video from a scene, and bills credits.
Everything else — the Photoshop panel, `kwik`, the runtime, the templates — is free
and works offline. 1 credit = $0.1.

## What costs money

| tool | credits | per | what it does |
| --- | --- | --- | --- |
| `cast_render` | 2 | image | Render one page image (or a background plate) with the book's Cast LoRAs. Costs 2 credits. Returns a job id; poll job_status. |
| `tts_speak` | 1 | minute | Narrate text with a voice pack. Costs 1 credit per started minute. |
| `video_clip` | 5 | second | Animate a keyframe into a clip. Costs 5 credits per second of output. |
| `cast_train` | 40 | lora | Train a Cast LoRA for a new subject. Costs 40 credits and takes minutes. |

A ten-page book is about 290 credits (40 images, 10 minutes of narration, ten
4-second clips). Local work — creating a project, adding pages, editing layers,
checking assets, running the Simulator — is free and never leaves the machine.

## The shape of a job

```
POST /v1/jobs            -> 202 {job_id, state, credits_estimated, credits_available}
GET  /v1/jobs/<job_id>   -> {state, credits_charged, output_url}
GET  /v1/credits         -> {credits_available, credit_usd, tools[]}
POST /mcp                -> the same tools over MCP, for an agent
```

`Idempotency-Key` is required on a submit: a retry with the same key returns the
same job and costs nothing. Without one the API answers 400.

## What a refusal looks like

A 402 is not an error to retry — it is a decision to make:

```json
{ "error": "insufficient_credits", "estimated_cost": 2, "credits_available": 0,
  "top_up_url": "https://kwiksher.com/credits", "retry_after": 0 }
```

Over MCP the same body arrives as a **tool result** with `isError: true` and HTTP
200. Read the numbers; do not loop on it.

## A book, end to end

```bash
kwik new my-book                     # free: clone template, install modules
kwik book set my-book p1 --tags ellie,meadow --action "@ellie walks through @meadow."
kwik cloud render --scene .kwik/scenes/my-book/p1.json --book my-book --page p1
kwik cloud wait <job_id> --download .kwik/out
kwik asset check && kwik run         # free: gates and the Simulator
```

A scene names the `@tags` in the frame and one sentence of action. Every `@tag` in
the action must be in `--tags`, or the command refuses: a render must not invent a
character.

## Rules

- Never put a licence key in a command line, a log or a commit — `kwik cloud login`
  prompts for it and stores it 0600.
- Local steps never need the cloud, and the Simulator never needs a key.
- Do not retry a 402 in a loop; read `credits_available` and `top_up_url`.
