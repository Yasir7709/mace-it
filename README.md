# Mace it AI Offline — offline AI images on your iPhone

Mace it AI Offline (shown as “Mace it AI” under the icon) is an iPhone app (iOS 18+) for making images with Stable Diffusion 1.5 models
that run **100% on the phone**. Nothing is uploaded anywhere.

> **Current version: Phase 4.** Real on-device generation works with **Core ML**
> models and with single-file SD 1.5 **`.safetensors`** checkpoints (run with MLX on
> the GPU): text-to-image and Edit Picture. MLX models also get **LoRAs**,
> **painted-area edits (inpainting)** and **hi-res fix**. The built-in **Preview**
> engine (test images, no model) is still there for testing.

You don't need a Mac. GitHub builds the app for you in the cloud, and you install it
from Windows.

---

## 1. Put the code on GitHub

1. Make a free account at <https://github.com> if you don't have one.
2. Click **+** (top right) → **New repository**. Name it e.g. `lumina`.
   Choose **Private** (recommended) and click **Create repository**.
3. Install **GitHub Desktop** for Windows: <https://desktop.github.com>. Sign in.
4. In GitHub Desktop: **File → Clone repository**, pick your new repo, choose a folder
   on your PC, click **Clone**.
5. Copy **all files of this project** into that folder (including the hidden
   `.github` folder — in File Explorer turn on *View → Show → Hidden items*).
   The folder should contain `project.yml`, `README.md`, `.github`, `App`, `UI`, …
6. Back in GitHub Desktop: type a summary like "Phase 1", click **Commit to main**,
   then **Push origin**.

## 2. Build the app and download the .ipa

1. Open your repository on github.com and click the **Actions** tab.
   (If asked, click "I understand my workflows, go ahead and enable them".)
2. Pushing to `main` starts a build automatically. You can also start one by hand:
   click **Build iOS app** on the left → **Run workflow** → **Run workflow**.
3. Wait about 10–15 minutes until the circle turns into a green ✓.
4. Click the finished run, scroll to **Artifacts**, and download **Mace-it-AI-Offline-ipa**.
   Unzip it. Inside are two files:
   - `Mace-it-AI-Offline.ipa` — use this one first. Works with any Apple ID.
   - `Mace-it-AI-Offline-memory-entitlement.ipa` — same app, but also asks iOS for extra memory.
     Try it later; if the install fails with an "entitlement" error, use `Mace-it-AI-Offline.ipa`.

If the build fails (red ✗), click the failed step to read why, or download the
`build-log` artifact.

## 3. Install on your iPhone from Windows (Sideloadly)

1. Install **iTunes** and **iCloud** for Windows from Apple's website
   (the *non*-Microsoft-Store versions if possible — Sideloadly's site links them).
2. Download **Sideloadly** from <https://sideloadly.io> and install it.
3. Connect the iPhone with a USB cable. Unlock it and tap **Trust this computer**.
4. Open Sideloadly. Drag `Mace-it-AI-Offline.ipa` into the window, enter your Apple ID email,
   click **Start**, then enter your Apple ID password when asked.
   (A spare Apple ID is fine.)
5. On the iPhone: **Settings → General → VPN & Device Management** → tap your
   Apple ID under "Developer App" → **Trust**.

**Free Apple ID = re-sign every 7 days.** Apps installed with a free Apple ID stop
opening after 7 days. Just connect the phone and run Sideloadly again with the same
.ipa — your images and models stay. (A paid Apple Developer account lasts a year.)

*AltStore alternative:* install AltServer on Windows from <https://altstore.io>,
install AltStore on the phone, then open the .ipa in AltStore → My Apps → **+**.
AltStore can refresh the 7-day signature over Wi-Fi.

## 4. Turn on Developer Mode (iOS 16 and later)

1. After installing once, go to **Settings → Privacy & Security → Developer Mode**
   (near the bottom). If you don't see it, try installing with Sideloadly first.
2. Switch it **on**, tap **Restart**.
3. After the restart, tap **Turn On** and enter your passcode.

## 5. Get models and LoRAs

Only **Stable Diffusion 1.5** files work. Look for "SD 1.5" as the base model.

- **Civitai** — <https://civitai.com>. Use the filters: *Base model: SD 1.5*,
  type *Checkpoint* (for models) or *LoRA*. Download the **.safetensors** version
  ("pruned fp16" files of ~2 GB are best for phones).
- **Hugging Face** — <https://huggingface.co>. Search for "stable diffusion 1.5".
  Download single-file `.safetensors` checkpoints (they run with MLX).

### Single-file SD 1.5 checkpoints (MLX)

1. On Civitai, filter **Base model: SD 1.5**, type **Checkpoint**, and download the
   **.safetensors** file (fp16 "pruned" ~2 GB files import fastest; ~4 GB fp32 files
   work too). SD 1.5 **inpainting** checkpoints work too (best for painted-area edits).
   SDXL, SD 2.x, SD3 and Flux files are refused with a message.
2. **Models → Import File →** pick the file. Mace it AI checks the header, then converts it
   **once** into its own fast fp16 format (progress bar, about 1–3 minutes, needs
   ~2.5 GB free). Your original file is only read: you can delete it afterwards.
3. MLX models work at any size that is a multiple of 64 (all aspect-ratio chips),
   with Euler A, Euler, DDIM, DPM++ 2M and DPM++ 2M Karras, and CLIP skip 1–2.
4. Models imported before Phase 3 show **Convert for MLX** on their card: tap it once.

MLX models need the CLIP tokenizer (vocab.json + merges.txt). The GitHub build puts it
inside the app automatically. If that download failed, Mace it AI uses the one inside an
imported Core ML model, or you can import `vocab.json` and `merges.txt` from
<https://huggingface.co/openai/clip-vit-large-patch14> with Import File.


### Core ML model to test Phase 2 (recommended)

Apple publishes ready-made SD 1.5 Core ML models. Use the **6-bit "palettized"**
one: it's about 1 GB instead of 2.5 GB, so it fits iPhone memory more easily.

1. On the iPhone, open Safari and go to
   <https://huggingface.co/apple/coreml-stable-diffusion-v1-5-palettized/tree/main>
2. Download **`coreml-stable-diffusion-v1-5-palettized_split_einsum_v2_compiled.zip`**
   (tap the file, then the download ↓ button).
   - Pick the **`split_einsum`** + **`compiled`** file. `split_einsum` runs on the
     iPhone's Neural Engine; `original` is for Mac GPUs; `packages` files are not
     compiled and won't import.
   - If that exact name isn't there, any zip with **split_einsum** and **compiled**
     in its name works. The non-palettized alternative is
     <https://huggingface.co/apple/coreml-stable-diffusion-v1-5/tree/main> →
     the `split_einsum` … `compiled` zip (bigger, ~2.5 GB).
3. In Mace it AI: **Models → Import File →** pick the zip. Unzipping a 1–2.5 GB file takes
     a minute and needs about twice that much free space.

A Core ML model must contain `TextEncoder.mlmodelc`, `Unet.mlmodelc` (or
`UnetChunk1.mlmodelc` + `UnetChunk2.mlmodelc`), `VAEDecoder.mlmodelc`, `vocab.json`
and `merges.txt`. `VAEEncoder.mlmodelc` is optional but needed for **Edit Picture**.
If something is missing, Mace it AI tells you which file.

Never use `.ckpt` files: they can contain unsafe code, and Mace it AI refuses them.

**Importing:**

1. Download the file on your iPhone (Safari saves to **Files → Downloads**), or copy it
   from your PC to iCloud Drive.
2. In Mace it AI, tap the **menu button** (top-left ☰) or the **Models** tab →
   **Import File**, then pick the file. Several files at once work too.
3. Mace it AI reads just the file's header to check it. SD 1.5 checkpoints go to
   *Base Models*; SD 1.5 LoRAs go to *LoRAs*. SDXL, SD 2.x, SD3 and Flux files are
   refused with a message saying what they are.
4. Tap a model to select it (✓). Swipe left to delete.

Tip: you can copy a model into **Files → On My iPhone → Mace it AI** first, then pick it
there with **Import File** (it still has to be imported). That folder also holds your
created images (`Generated`), each with a `.json` file listing its settings.

## 6. Using the app

- **Imagine tab:** type in "Type to imagine…" and tap the white ↑ button.
  The prompt appears in a bubble with live cards: "Sampling… 4/20", time, and settings.
  Tap ■ to stop.
- **Photo strip / +:** pick a recent photo (or Photos / Camera / Files) to switch to
  **Edit Picture**. Strength 100% ignores the photo; lower keeps more of it.
- **Chips** above the text box: model (including **Preview**), aspect ratio
  (2:3, 3:2, 1:1, 9:16, 16:9). Core ML models show one locked size instead
  (e.g. "This model only supports 512×512"). The Generate / Edit Picture pill is
  inside the text box.
- **Images chip (1–4):** how many images one Send makes. They are made one by one and
  each appears when it's done (Settings › Advanced › Performance › "Generate at the same
  time" makes them in one batch when there's enough free memory).
- **Settings (⚙︎ or sliders button):**
  - **Simple** (default): pick Very Low, Low, Medium, High or Ultra. Each shows the time
    per image measured on this phone for the selected model ("~?" until you've made one).
    Save a model's **recommended settings** (from its Civitai page) and the levels start
    from them.
  - **Advanced**: every setting, in cards. Tap **ⓘ** next to any setting for a short
    explanation. Changing something by hand shows the level as "Custom".
- **Tap an image:** Save to Photos, Share, Remix (same prompt + settings, new seed),
  Edit (use it as the starting picture), Info (all settings, speed, LoRAs and layers).
  Pinch where you want to zoom, drag to look around, double-tap to zoom in on a spot
  (double-tap again to reset), swipe for the next one.
- **Gallery › Select:** tap images (or Select All), then Save to Photos, Share or Delete.

### LoRAs (MLX models)

- Import SD 1.5 LoRA `.safetensors` files with **Import File** (Kohya `lora_unet_…` /
  `lora_te_…` files and diffusers/PEFT `lora_A`/`lora_B` files). LoRAs for other model
  types (e.g. SDXL) are kept but marked **Not compatible**.
- Each LoRA shows a badge for the selected model: green **Works**, yellow **Partial**
  ("Applies X of Y layers") or red **Not compatible** (with the reason). Compatible ones
  are listed first. When you switch models, LoRAs that don't work are turned off
  automatically and turned back on when you switch back.
- Tap the **LoRA** chip above the text box (it shows how many are active; an orange dot
  means a switched-on LoRA can't be used with this model) to set each weight (-1.0 to
  2.0, start with 0.8). The model menu shows "X of Y LoRAs work" under each model.
- **Test LoRA** on a card makes two small images with the same seed (LoRA off and on)
  and tells you how much it changed the picture.
- **Trigger words** from the LoRA file are shown on its card; tap one to add it to your
  prompt. LoRAs with number-only file names use the name stored inside the file, and
  you can **Rename** any LoRA.
- Changing LoRAs or weights takes a few seconds before the next image (the model is
  reloaded clean, then the LoRAs are mixed in), so the base model never gets damaged.
- Linear layers, 1×1 and 3×3 convolutions (LoCon) are applied. LyCORIS LoHa/LoKr parts
  are skipped.

### Paint area (inpainting, MLX models)

1. In **Edit Picture**, tap **Paint area** under the photo.
2. Paint the part that should change (red). Use the slider for brush size, Eraser,
   Undo or Clear, then **Done**.
3. Describe the whole picture you want and send. Only the painted area changes, with
   soft edges. Strength (75 % by default with a painted area) applies to that area.
4. SD 1.5 inpainting checkpoints give the cleanest results; normal models work too.

### Hi-res fix (MLX models)

Settings › Advanced › **Hi-res fix**: makes the image at your size, enlarges it 1.5×,
then runs a second pass at about 50 % strength with its own steps (e.g. 512×768 →
768×1152). It uses tiled decoding to save memory, and warns or skips if memory is too
low. It takes roughly twice as long. The bigger side is capped at 1024 px; memory is
freed first, and if there still isn't enough it uses 1.25× or skips the pass with a note.

### Extend picture (outpainting, MLX models)

1. Attach a photo (Edit Picture) and tap **Extend**.
2. Choose directions (up / down / left / right / all around) and how much (25 %, 50 %,
   100 %), or pick a target shape (e.g. turn a square portrait into 2:3 to show more of
   the body) and where the original sits. The preview shows the bigger canvas.
3. **Use this canvas**, then send. Leave the box empty for an automatic prompt (shown in
   small grey text; tap it to edit), or describe the full scene. Only the new area is
   painted; the original stays, blended over ~56 px with matched colour and a light
   second pass along the seam. **Undo extend** brings back your photo.
4. Big canvases are made at a size the model handles (longest side 768) with tiled
   decoding. Core ML models can't extend.

### Phase A additions

- **Edit and Extend keep the photo's shape.** MLX works at longest side 768 (512 when
  memory is low). Core ML models are fixed at 512×512, so the photo is fitted with padding
  or cropped (Settings › Size › "Photos for Core ML"). The size chip shows "Photo · W×H".
- **Empty prompt while editing**: the prompt of the gallery image is used, or what the
  iPhone recognises in an outside photo. No negative prompt is added; only the words in
  your own negative prompt box are used.
- **Long prompts (MLX)**: no 77-token limit. Use `BREAK` to start a new part, and
  `(word:1.2)`, `(word)` (= 1.1) or `[word]` (= 0.9) to weight words. Core ML models
  show a live "used/77" counter that turns orange when the end will be cut.
- **Recommended settings from Civitai** (Models › model card): the file's fingerprint is
  looked up online once, then you review and **Apply & save**. Trigger words and the
  suggested negative prompt are saved with insert buttons. Works offline afterwards.
- **Presets** (Settings › Presets): save, apply, rename, update, duplicate and delete your
  settings; link a preset to models so it applies when you pick them ("Auto-apply linked
  presets", on by default).
- **Menus**: frosted size and image-count menus; the viewer's "…" menu (and long-press on
  any image) has Copy seed, Use for Edit, Extend, Show in Gallery and Delete. Info has
  copy buttons next to the prompt and the seed.


### Safe mode

Settings › **Safe mode** (off by default). When on, it quietly adds words like “nude,
explicit” to what the AI should avoid (they never appear in your prompt), uses a Core ML
model's own safety checker when it includes `SafetyChecker.mlmodelc`, and blurs any image
the iPhone's on-device check flags. (That last check only works when iOS allows it for
this app; otherwise it's skipped.) Hidden images are saved blurred with “Hidden by Safe
mode”; with Safe mode off you can tap **Show original** in the viewer. Info shows a
shield on images made with Safe mode on.

### Settings

- **Simple**: one Quality control (Very Low → Ultra) with a single line showing steps,
  sampler and the time measured on this phone, plus Safe mode and Hi-res fix.
- **Advanced**: compact sections (Generation, Image, Quality extras, Performance, Storage,
  About) that open and close. Tap the small ⓘ next to any setting for an explanation.
- **Recommended settings** per model are now in **Models** → the model's card.

### Speed tips (Core ML)

- Keep **Settings › Keep model in memory** on. The model then loads once (in the
  background as soon as you pick it or open the app; a small "Loading model…" shows
  next to the model chip) and every later image starts right away.
- **Core ML runs on: CPU + Neural Engine** is right for `split_einsum` models.
  **Check where the model runs** (Settings) shows how much of the Unet really runs on
  the Neural Engine, GPU and CPU.
- **Live preview** can be set to Off or every 1–10 steps. Previews are made straight
  from the sampling data, so they cost almost nothing.
- Tap an image › **Info** › **Speed** to see model load time, time before the first
  step, seconds per step, image decode time and compute units.

## 7. Known limits

- **SD 1.5 only.** SDXL, SD 2.x, SD3 and Flux are refused.
- **LoRAs only work with MLX models** (single `.safetensors` checkpoints),
  not Core ML models. Painted-area edits and hi-res fix are MLX-only too.
- **Edit Picture runs Steps × Strength steps** (e.g. 25 steps at 50 % = 13 steps);
  the number is shown under the Strength slider.
- **Core ML models make one size only** (the size they were built for, usually
  512×512), and only offer the DPM++ 2M and PNDM samplers. The first image after
  loading a Core ML model can take a minute while iOS prepares it for the Neural Engine.
- **MLX models** use more memory than Core ML (about 2 GB for the model plus working
  memory). If iOS closes the app, use 512×512, close other apps, or install the
  extra-memory version of the .ipa. Prompts longer than 77 tokens are cut (you'll see
  a short message).
- **Expected speed (Phases 2–3, iPhone 17 Pro, 512×512, 20 steps):** roughly
  10–30 seconds per image on Core ML, a bit slower on MLX. The first image after
  opening the app is slower because the model has to load.
- **Memory:** an SD 1.5 model needs about 2–3 GB of RAM while generating.
  Keep "Keep model in memory" on for speed, or turn it off if iOS closes the app.
  The extra-memory entitlement helps but isn't required.
- **Storage:** each model is about 2–4 GB.

## Project layout (for the curious)

```
project.yml                  XcodeGen description (turned into an Xcode project in the cloud)
.github/workflows/           the cloud build that makes the .ipa
App/                         app entry, shared state, generation controller, Info.plist, icon
UI/                          all screens (feed, composer, viewer, settings, models, gallery)
Engines/Protocol/            the ImageGenerationEngine protocol + request/progress types
Engines/Fake/                Preview engine (test images, no model)
Engines/CoreML/              Core ML engine (apple/ml-stable-diffusion)
Engines/MLX/                 MLX engine: SD 1.5 text encoder, UNet, VAE, samplers, tokenizer, converter
Models/                      model library, importer (with unzip), .safetensors + Core ML checkers
Settings/                    settings (saved as JSON)
Storage/                     folders, gallery (PNG + JSON sidecar), photo library helpers
```

To change the Xcode version used by the cloud build, edit `XCODE_VERSION` at the top of
`.github/workflows/build-ios.yml`.

## Desktop preview (optional, for checking the design)

`Cargo.toml` and the `DesktopPreview/` folder are a small desktop copy of the
screens with the same placeholder engine, used to check the design on a computer.
It is **not** part of the iPhone app and the GitHub build ignores it. You can
leave it out of your repository if you like.
