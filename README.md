# Mace it AI Offline — offline AI images on your iPhone

Mace it AI Offline (shown as “Mace it AI” under the icon) is an iPhone app (iOS 18+) for making images with Stable Diffusion 1.5 and **SDXL**
models (including Pony, Illustrious and NoobAI) that run **100% on the phone**. Nothing is uploaded anywhere.

> **Current version: Phase B (SDXL).** SDXL single-file checkpoints and SDXL LoRAs now
> work with MLX, and Core ML SDXL bundles work too (see “SDXL models” below).
> Earlier: Real on-device generation works with **Core ML**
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
4. Open **Releases** on the right of the repository page (or `/releases/tag/latest`) and
   download from the **latest** release (it is replaced by every build). There are two files:
   - `Mace-it-AI-Offline.ipa` — use this one first. Works with any Apple ID.
   - `Mace-it-AI-Offline-memory-entitlement.ipa` — same app, but also asks iOS for extra memory.
     Try it later; if the install fails with an "entitlement" error, use `Mace-it-AI-Offline.ipa`.

If the build fails (red ✗), click the failed step to read why; the last step
("Show the end of the build log") prints the end of the log.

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

**Stable Diffusion 1.5** and **SDXL** files work (SDXL includes Pony, Illustrious and
NoobAI, which are SDXL underneath). Look for "SD 1.5", "SDXL 1.0", "Pony",
"Illustrious" or "NoobAI" as the base model. Flux, SD3, SD 2.x, Qwen-Image, Anima and
video models are refused with a message that names the family.

- **Civitai** — <https://civitai.com>. Use the filters: *Base model: SD 1.5*,
  type *Checkpoint* (for models) or *LoRA*. Download the **.safetensors** version
  ("pruned fp16" files of ~2 GB are best for phones).
- **Hugging Face** — <https://huggingface.co>. Search for "stable diffusion 1.5".
  Download single-file `.safetensors` checkpoints (they run with MLX).

### Single-file SD 1.5 checkpoints (MLX)

1. On Civitai, filter **Base model: SD 1.5**, type **Checkpoint**, and download the
   **.safetensors** file (fp16 "pruned" ~2 GB files import fastest; ~4 GB fp32 files
   work too). SD 1.5 **inpainting** checkpoints work too (best for painted-area edits).
   (SDXL files are explained in the next section.)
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


### SDXL models (MLX) — Pony, Illustrious, NoobAI, SDXL 1.0

1. **Before importing**, open **Models** and look at **SDXL import size** at the top:
   - **Small (4-bit)** — about 3 GB, needs the least memory. Start with this.
   - **Balanced (8-bit)** — about 4.4 GB, slightly better detail, needs more memory.
   - **Automatic** picks 4-bit when the app may use less than about 6 GB.
   The text encoders are always 8-bit and the VAE stays full quality.
2. **Models → Import File →** pick the SDXL `.safetensors` checkpoint (usually 6–7 GB,
   it must include the VAE — most "baked VAE" files do). It's converted **once** on the
   phone with a progress bar (several minutes; needs the size above plus ~0.5 GB free).
   Your original file is only read: delete it afterwards to save space.
3. The card shows **MLX Swift**, the family (**SDXL**, or **SDXL · Pony / Illustrious /
   NoobAI** when the name or Civitai says so), **Small · 4-bit** or **Balanced · 8-bit**,
   and the size on disk.
4. When an SDXL model is selected, the size chip shows SDXL sizes: **1024×1024,
   832×1216, 1216×832, 896×1152, 1152×896**, and **Fast** sizes **768×768, 640×960,
   960×640** (quicker, lower quality). The Simple quality levels adapt (Very Low/Low use
   the Fast sizes; Medium = 25 steps at full size, e.g. 832×1216).
5. Everything else works like SD 1.5: samplers, steps, CFG, seed, negative prompt, long
   prompts and `(word:1.2)` weighting, live preview, Stop, Edit Picture, Paint area and
   Extend. **Hi-res fix is off for SDXL** (it already makes big images).
6. **CLIP skip:** SDXL always uses the second-to-last text layer, which is what Pony,
   Illustrious and NoobAI mean by "CLIP skip 2". Those models also get anime-friendly
   defaults (Euler A, CFG 6.5) unless you save your own Recommended settings.
7. **How it saves memory:** the two text encoders are loaded, used and freed first; then
   the UNet makes the image; then the VAE decodes it in small tiles in full precision
   (SDXL's VAE makes black images at half precision). Before each step the app checks
   free memory and shows a message instead of crashing.

**How long does it take?** SDXL is much slower than SD 1.5: expect roughly **1–3 minutes
per image** on an iPhone 17 Pro (768×768 is quickest, 1024×1024 with 25+ steps is the
slowest). The first image also loads the model (up to a minute). The app shows this
estimate before your first SDXL image, and later shows the time it measured.

**SDXL LoRAs:** import Kohya SDXL LoRAs (`lora_unet_…`, `lora_te1_…`, `lora_te2_…`) as
usual. They're applied "on the fly" on top of the 4/8-bit model, so turning them on, off
or changing the weight is instant (no reload). Badges: SDXL LoRAs say **Works** only on
SDXL models, SD 1.5 LoRAs only on SD 1.5 models. Conv-layer parts of LoCon/LyCORIS
files are skipped (the card shows how many layers apply).

**Core ML SDXL (optional):** pre-converted Core ML SDXL bundles (a folder or .zip with
`TextEncoder.mlmodelc`, `TextEncoder2.mlmodelc`, `Unet.mlmodelc`, `VAEDecoder.mlmodelc`,
`vocab.json`, `merges.txt`, e.g. coreml-community 6-bit SDXL models) run with Apple's
SDXL pipeline on the Neural Engine. Each part is loaded only while needed. Like other
Core ML models they make one fixed size (read from the bundle), and LoRAs don't apply.

**Memory available to app** (Settings › Storage) shows free memory, the app's limit and
whether the extra-memory entitlement is active. For SDXL, install the
`…-memory-entitlement.ipa` if your Apple ID allows it.


### Speed: fast LoRAs and faster decoding (MLX)

**Speed LoRAs** (SDXL-Lightning, Hyper-SD, DMD2, LCM-LoRA, Turbo) make good images in
4–8 steps. Import one like any LoRA; the app recognises it from its name or metadata and
shows a yellow **⚡ Speed** badge.

- Turn it on: a bar above the composer offers **Use fast settings** (for example
  "4 steps · CFG 1 · Euler · Trailing"). One tap sets steps, CFG, the right sampler and
  the LoRA weight (from its metadata, or 1.0). Turn the LoRA off and your previous
  settings come back.
- New samplers for these LoRAs: **LCM**, **Euler · Trailing** (sgm_uniform) and
  **Euler A · Trailing**. They work for SD 1.5 and SDXL.
- At **CFG 1** the app skips the negative prompt's half of the work, so each step is
  about twice as fast.
- **Simple › Fast** (SDXL models): uses an imported speed LoRA (turning it on if
  needed). Without one it explains where to get one (search Civitai or Hugging Face for
  "SDXL Lightning 4-step", "Hyper-SDXL 8-step" or "DMD2 SDXL").

**Faster SDXL decode:** the VAE now runs in fp16, and only a stage that would overflow
(the cause of black images) is redone in fp32. The whole image is decoded at once
when there's enough memory, and in 512 px tiles otherwise.

**Tiny decoder (TAESD / TAESDXL, bundled, ~2.4 MB each, MIT licence):** used for live
previews, so previews no longer slow sampling. **Settings › Advanced › Image › Fast decode**
also uses it for the final image (much quicker, slightly softer).

**Info › Speed** now also shows the SDXL model size (Small · 4-bit / Balanced · 8-bit)
and the peak memory used for that image.

### Reliability and workflow (Phase D)

- **SDXL decode memory:** the SDXL model is now really freed before the picture is
  decoded (unless "Keep model in memory" is on *and* there's room for both). Before,
  it stayed in memory by mistake, which made 832×1216 crash at the end. "Keep model in
  memory" now works for SDXL too: off = the model is loaded for each image (slower, less
  memory). SDXL always decodes in tiles (Tiled VAE shows "Auto"); the tile size
  (512, 256 or 128 px) is picked from free memory. Only the decoder half of the VAE is
  loaded, in fp16, with fp32 only for a stage that would overflow.
- **Finish last image:** the finished picture data is saved just before decoding. If iOS
  closes the app at that moment, the next launch offers **Finish last image**. It also
  shows a short note with free memory at each stage, also saved in
  `crash-notes.txt` (Files app › On My iPhone › Mace it AI).
- **Extend:** the new area is always made from fresh noise (100 %) with at least 25 steps;
  the Strength slider is hidden while extending (it only affects painted areas).
- **Auto prompt:** images made here keep their prompt inside the PNG file (even after
  saving to Photos). Edit/Extend with an empty box uses that prompt, or finds the same
  picture in the Gallery. Only outside photos get an on-device description such as
  "photo of a person, indoors, soft warm light".
- **Recommended settings:** the exact file fingerprint (SHA-256 of the original
  .safetensors) is used; models imported earlier can **pick the original file** once.
  Settings come from Civitai's example images with generation data (or the model
  description). The result says where it came from ("Hash match · 32 example images").
  Tap that line 3 times to see the web addresses and status codes, for reporting problems.
- **Long-press menu:** standard iOS menu with a preview: Copy seed, Copy prompt, Use for
  Edit, Extend, Show in Gallery, Delete.
- **Queue:** while an image is being made, Send adds the next one to a queue (up to 10).
  Each queued job keeps the settings, model, LoRAs and photo it had when you tapped Send.
  Waiting jobs show as "Queued · #2" cards. **Queue · N** opens the list to remove,
  reorder or clear. Stop stops only the current image; long-press Stop for **Stop all**.
  In the background the queue pauses and continues when you come back.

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

### Upscaler (make an image 2x or 4x bigger)

1. Easiest: Models › **Upscalers** › tap **Download** on "Real-ESRGAN x4plus" (realistic,
   64 MB) or "Real-ESRGAN x4plus Anime 6B" (anime, 17 MB). They come from the official
   Real-ESRGAN GitHub releases; after the download they work fully offline. If the
   download fails you see the reason; then download the same .pth in Safari and use
   Import File (backup). Other ESRGAN files (.pth or .safetensors) can be imported too.
2. Models › **Import File** › pick it. The app checks that it is an upscaler (RRDBNet)
   and reads its scale (2x / 4x) and type (Standard 23 blocks or Anime 6B). It appears
   under **Upscalers**; tap a card to choose which one is used.
   (.pth files are read safely: no code inside them is ever run.)
3. Open an image and tap **Upscale** in the action bar: a small glass popover shows
   **2x** and **4x** with the final size under each (capped sizes say "max"), plus a
   Realistic / Anime chip when both are installed (your choice is remembered). Tap 2x
   or 4x to start. (Or long-press an image in the feed or Gallery › Upscale.)
4. The NEW image appears like a generating one: in the feed and Gallery a card that
   starts blurred and fills in sharp tile by tile, with a 2x/4x badge, a progress ring
   and a Stop button. In the viewer a small floating card (bottom-right) shows the same;
   drag it to another corner, or fling it off the side to shrink it to a pill. The
   original is never changed and you can keep zooming it. If an image is being made,
   the upscale waits in the queue.
5. When it is done: "Upscaled 4x · Saved" with a **View** button. The new image sits
   next to the original in the Gallery; its Info says "Upscaled 4x with …" and keeps
   the original prompt. Stopped or failed upscales leave nothing behind.

Notes: any loaded Stable Diffusion model is unloaded first so memory stays free. The
image is processed in overlapping tiles (96–256 px, chosen from free memory) and blended,
so there are no seams. The longest side is capped at 4096 px (you get a note if that
happened). A 4x model used for 2x runs at 4x and is then scaled down with high quality.
"Compact" upscalers (realesr-general, animevideo) and other types (SwinIR, DAT) aren't
supported. Expect roughly 20 s–2 min per image, depending on size and phone.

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

### Chat (on-device AI character that sends pictures)

The middle tab is now **Chat** (Imagine | Chat | Gallery). The ☰ button still opens
Models, which now has two tabs: **Image models** and **Chat models**.

1. ☰ › Models › **Chat models** › **Download** on "Qwen2.5 3B Instruct (4-bit, ~1.8 GB)"
   (from Hugging Face: mlx-community/Qwen2.5-3B-Instruct-4bit). Use Wi-Fi. After that it
   works offline. Other MLX chat models: paste a name such as
   `mlx-community/Llama-3.2-3B-Instruct-4bit` under "Import from Hugging Face".
2. Open **Chat**. The example character "Mia" is ready; tap her name to switch
   characters, **Create character**, or **Edit**. A character has a name, an age (18 or
   older, always), an avatar (pick from Gallery or generate one), a personality, a fixed
   APPEARANCE used in every picture, an optional fixed seed, and an optional LoRA with
   trigger words. The pencil button starts a **New chat**; each character keeps its own
   conversation.
3. Type and send. The reply appears word by word (Stop button while it writes). The
   pill next to the text field switches **Fast** (short replies) / **Detailed**.
4. Ask for a picture ("send me a selfie", "show me…"). The character answers and an
   **Imagine** card appears under the reply, fills in while the picture is made, and
   then shows it. Tap it for the normal viewer (Save, Share, Upscale…). The picture is
   also saved in the Gallery (Info shows the character's name).

**Chat history:** every chat is saved on the iPhone. The pencil button starts a **New chat**
and keeps the old one. In the Chat tab the ☰ button opens the **Chats** drawer: search
(titles and messages), New chat, Pinned, Today, Yesterday, Previous 7 days and Older. Each
row shows the character, an automatic title from your first message, the last message
and the time. Swipe or long-press a row to Rename, Pin/Unpin or Delete. Deleting a chat
never deletes its pictures from the Gallery. **Models** is at the bottom of the drawer.
Picking another character opens that character's latest chat (or a new one).

**Pictures only when you ask.** The app (not the chat model) decides: a picture is made
only when your latest message clearly asks to see something ("show me", "send a
pic/photo/selfie", "make a picture", "let me see", "what are you wearing", "صورة",
"وريني"…), or when the **📷 Photo** chip in the composer is on (it switches off after one
message). The phrase list lives in one place, `Chat/ChatPrompts.swift` › `PictureRequest`,
so you can add more. Any picture line the model writes on its own is removed. Replies
that look like a prompt or tag list are written again once; the chat never shows prompt
text or an empty bubble.

**Attached photos:** the current chat models can't see images, so an attached photo gets
the note "This chat model can't see images yet." and never starts a picture.

**Actions:** under each reply: Copy, Share, Regenerate, Delete, More, and how long the reply
took. Long-press your own message: Copy, Edit (continues the chat from the edited
message), Delete. Long-press a picture: Save, Share, Regenerate picture, Upscale, Delete.
The small ✕ on a picture that is being made stops it (Retry brings it back); stopping
from Imagine updates the chat card the same way.

**Same look every time:** the character's appearance is put first in every picture prompt
with extra weight `(appearance:1.2)`, the fixed seed is on by default, and words about
hair, eyes or face are removed from the scene the chat writes.

**Mia = a new girl every chat:** every new chat with the built-in Mia makes a random adult
persona (20–30) once, when the chat starts: background (Saudi, Gulf, Levantine, Egyptian,
Moroccan, Persian, Turkish, European, Russian, Ukrainian, Scandinavian, Latina, American,
Brazilian, Japanese, Korean, Chinese, Indian, African, mixed), a vibe (gamer girl, gym girl,
fashion model, college student, artist, nurse, office girl, e-girl, goth, girly-pink, elegant,
sporty) with matching outfits and home, a fun and flirty texting style (Arab backgrounds text
in their dialect when you write Arabic), one appearance block used word for word in all her
pictures, and her own seed. Inside one chat she never changes. The header shows
"Mia · gamer girl"; her first picture becomes that chat's avatar. **Save as character** (header
menu or a picture's long-press menu) copies her into a normal character with a fitting
suggested name. A character saved with empty fields gets them filled from its name on the first
chat (e.g. Jawahir → Saudi), and a toast offers "Edit". Characters are always adults (18+).

**Pictures win:** when a picture is allowed, the Imagine card appears at once ("taking the
pic…"). If the reply refuses the picture, it is written again once ("she agrees playfully");
if it still refuses, a short line like "ok fine… just for you 😏" is shown. Menus scroll and
open upward when there's no room below.

**Model checks:** the first time a chat model loads, it is asked "The capital of France is"
(greedy, a few tokens). If the answer doesn't contain "Paris", the model isn't used: its card
says "This model type isn't supported yet" (with "Test again") and your previous working model
is selected again. During chat, a reply that starts as unreadable text (many "�", random
switching between scripts, or code) is stopped and replaced by "The model produced unreadable
text. Try another model." Before any Hugging Face download the real total size is shown;
over 5 GB you are warned first. Cancelling a download deletes its partial files. The memory
note on a chat model card has a **Free up memory** button (unloads all models, clears caches).

**Qwen3.5 fix:** mlx-community files are already converted to MLX format. The pinned library
(2.30.6) doesn't pass the file's "format: mlx" flag to the model, so the ported Qwen3.5 code
converted the weights a second time (every norm +1, conv weights re-ordered), which produced
the garbage. It now reads that flag itself and leaves MLX-format weights untouched (same as
mlx-swift-lm 2.31.3 and Python mlx-vlm).

**How chat pictures are made now (two steps):** step 1 — the chat model writes only the
reply (its instructions never mention pictures or prompts; anything in `<…>` or `[…]` and lines
like "image prompt:" are removed). Step 2 — only when a picture is allowed, a separate hidden
call writes one Stable Diffusion prompt for the photo being sent; it is never shown. A picture
is allowed when your message asks for one, the 📷 Photo chip is on, or right after a picture
you ask for a follow-up ("turn around", "closer", "another one", "from the side"…).
Final prompt = `(Appearance:1.2)` + nudity words (if asked) + outfit + scene without clothing +
"face visible" (unless the scene is from behind / lower body) + the character's **Photo style**
(or the global **Positive prompt**).

**One shared prompt builder (every model, every path).** Imagine, Remix, Edit, Extend, chat
pictures, Regenerate picture and avatars all use the same builder, whatever chat or image model
is selected (SD 1.5, SDXL, Core ML, MLX, Pony / Illustrious / NoobAI, any LoRA). In chat, the
**app** works out what she is wearing from what you wrote (English and Arabic: "nude", "naked",
"take off your bra", "remove your shorts", "no bra", "topless", "show me your tits", "put on a
red dress", "عارية", "بدون ملابس", "شيلي…"), never from the chat model. Removed clothes are taken
out of the prompt and never come back until you ask; nudity adds clear words to the prompt and
clothing words to the negative prompt, and words that would block it are taken out of the
negative. Safe mode works exactly like in Imagine (on = no nudity). Characters are always adults
(18+); the anti-minor checks stay. Long-press a chat picture › **Info** shows **Sent to the
model** (the exact final prompt and negative prompt); **Settings › About › Test chat prompt**
shows them for any message without making a picture.

**Characters** now also have a **Greeting** (first message of every new chat), a **Photo
style**, a default **aspect ratio** (9:16) and an optional **image model**. Replies stay in
character: a fixed roleplay rule is added (never "as an AI", reply in your language and
dialect), a reply that breaks character is written again once, and short hidden notes of what
you told the character are kept every ~10 messages. For text models the processed prompt is
reused between replies, so long character cards don't slow every reply.

**Settings › Advanced › Chat:** temperature (0.8), top-p (0.9), repetition penalty (1.1 over 64
tokens), reply length (Fast 200 / Detailed 500 tokens) and **Loop stop** (a reply stops and is
trimmed when the same character or piece repeats more than 8 times, e.g. "لا||||||||").
**Settings › Advanced › Generation › Positive prompt** is added to every image prompt.

**Downloads** (chat models, upscalers) show "1.8 / 4.3 GB · 12.4 MB/s · 3 min left" with Pause,
Resume and Cancel. After the app restarts they wait for Resume (finished files are kept). Chat
models can also be added with **Import from Files** (a folder or .zip with config.json, tokenizer
files and .safetensors, including split model-0000X-of-0000Y files).

**Qwen3.5 4B (vision):** "Qwen3.5 4B (4-bit, vision, ~2.9 GB)" from
mlx-community/Qwen3.5-4B-MLX-4bit is offered too (smarter, and it can see images). Attach a
photo and ask "what is written here?" or "describe this" — the photo of your latest message
is sent to the model (scaled to at most 768 px); the "can't see images" note only appears
for models without vision. Thinking mode is switched off (`enable_thinking = false`) and any
`<think>` text is never shown. Before it loads, any image model is unloaded; if there isn't
enough free memory you get a short message instead of a crash (the model card also warns).

How Qwen3.5 works in this app: the pinned chat library (mlx-swift-lm 2.30.6) doesn't know the
`qwen3_5` architecture, and the release that does (2.31.3) needs mlx-swift 0.31 plus a new
download stack (swift-huggingface, swift-xet, async-http-client, swift-nio). To stay safe with
Xcode 16.4, the Qwen3.5 model, its vision encoder and its processor were ported into
`Chat/Qwen35/` from mlx-swift-lm 2.31.3 (MIT) and registered with the pinned library.

**Bigger model:** "Qwen2.5 7B Instruct (4-bit, ~4.3 GB)" is also offered (smarter, slower).
Any mlx-community chat model (Qwen, Llama, Mistral, Gemma) can be imported; its chat
template is read from the model's tokenizer config. Models over 5 GB show a warning
(they may crash on iPhone).

How pictures are made: when a picture was asked for, the app tells the chat model to add
a hidden line `<image>…</image>` describing the current scene; the app removes it from
the chat and makes the picture from *appearance + scene + quality words for your image model* (natural sentences for
realistic SD 1.5/SDXL, tags for Pony / Illustrious / NoobAI). It uses the image model,
LoRAs and quality chosen in Imagine (plus the character's LoRA and fixed seed). If the
model forgets the line when you clearly ask for a picture, the app asks once more just
for the prompt. Nothing is made if the chat or prompt describes anyone under 18.

Memory: the chat model and an image model are never loaded together. Before a picture
the chat model is unloaded, and it reloads afterwards (a few seconds). Switching to
Imagine unloads it too.

If the GitHub build fails while compiling **MLXLLM / MLXLMCommon / Tokenizers / Jinja**
with a Swift-version error, the chat libraries need a newer Xcode than 16.4. Then, in
`.github/workflows/build-ios.yml`, set `XCODE_VERSION: "26.0"` (or the newest 26.x on the
macos-15 runner), and in `project.yml` remove the `exactVersion` pins of MLXSwift,
MLXSwiftLM, SwiftTransformers, SwiftCollections, SwiftCrypto and SwiftASN1 (use
`from:` instead). Everything else stays the same.

## 7. Known limits

- **SD 1.5 and SDXL only.** Flux, SD3, SD 2.x, Qwen-Image, Anima/Cosmos, HiDream,
  PixArt, Lumina and video models (Wan, HunyuanVideo, LTX…) are refused by name.
- **SDXL is slow and big:** about 1–3 minutes per image, 3–4.4 GB on disk after
  conversion, and it needs a lot of free memory (use Small 4-bit and 768×768 first).
  SDXL refiners and SDXL files without a VAE aren't supported.
- **LoRAs only work with MLX models** (single `.safetensors` checkpoints),
  not Core ML models. Painted-area edits and hi-res fix are MLX-only too.
- **Edit Picture runs Steps × Strength steps** (e.g. 25 steps at 50 % = 13 steps);
  the number is shown under the Strength slider.
- **Core ML models make one size only** (the size they were built for, usually
  512×512), and only offer the DPM++ 2M and PNDM samplers. The first image after
  loading a Core ML model can take a minute while iOS prepares it for the Neural Engine.
- **MLX models** use more memory than Core ML (about 2 GB for the model plus working
  memory). If iOS closes the app, use 512×512, close other apps, or install the
  extra-memory version of the .ipa. MLX prompts can be any length; Core ML prompts
  stop at 77 tokens (a counter shows it).
- **Expected speed (Phases 2–3, iPhone 17 Pro, 512×512, 20 steps):** roughly
  10–30 seconds per image on Core ML, a bit slower on MLX. The first image after
  opening the app is slower because the model has to load.
- **Memory:** an SD 1.5 model needs about 2–3 GB of RAM while generating.
  Keep "Keep model in memory" on for speed, or turn it off if iOS closes the app.
  The extra-memory entitlement helps but isn't required.
- **Storage:** each model is about 2–4 GB.

## Project layout (for the curious)

Design rules for future changes (dark theme, themed menus and popups only, no default iOS
blue) are in `CLAUDE.md`; the shared pieces are in `UI/Theme.swift` and
`UI/ThemedComponents.swift`.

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

### Menus, sizes, quality cards and poses (update)

- **Menus** (Model, Images, Size, Mode, Attach and every other menu) close the keyboard first,
  are exactly as tall as their rows, open above their button with a small arrow, scroll
  inside when there isn't room and never hide under the top bar, keyboard or home indicator.
  Rows are compact (44 pt). **Images per send** is one row of 1–4 pills.
- **LoRA chip** opens a small popup: a toggle per LoRA, a weight slider (0–2) when it's on,
  incompatible LoRAs folded into one row, and **Manage LoRAs…** for test, rename and delete.
- **Sizes:** one table everywhere (Imagine, characters, chat pictures). SD 1.5: 1:1 512×512,
  2:3 512×768, 3:2 768×512, 9:16 512×896, 16:9 896×512. SDXL: 1:1 1024×1024, 2:3 832×1216,
  3:2 1216×832, 9:16 768×1344, 16:9 1344×768.
- **Settings › Simple › Quality:** the next card peeks in, the edges fade and a thin bar
  shows the row scrolls. Each card shows its real steps and sampler and a time estimate from
  them (measured on this phone when known). With a speed LoRA on, every card uses its steps
  and shows a "Speed LoRA" tag.
- **Pose and camera in chat pictures:** the app reads poses ("on all fours", "lie on your
  back", "bent over", "sitting"…), views ("from behind", "turn around", "from the side",
  "from above", "mirror selfie", "POV"), framing ("full body", "close-up") and body-part
  requests ("show me your back / legs / butt"), in English and Arabic. They go near the
  start of the prompt with extra weight; "face visible" is dropped for back views,
  body-part focus and lower-body shots; a back view adds "face, looking at viewer, portrait"
  to the negative prompt; and a fixed seed changes when the pose or view changes. Info and
  Settings › About › Test chat prompt show the outfit, pose and view that were used.

### Chat with vision models: crash fix, memory, speed (update)

- **Crash fixed:** with Qwen3.5 vision models, a chat with a long history made the model
  compute word scores for every token of the whole chat at once (gigabytes), so old chats
  crashed and new ones didn't. Now only the last token's scores are kept and long chats are
  read in 512-token chunks. Earlier pictures are never sent to the model (only a note such
  as "[sent a photo: mirror selfie in her bedroom]"); only a photo you attach to the current
  message is, at most 448 px. Vision chats keep about the last 6,000 characters.
- **One model at a time:** a single memory manager unloads every other model (chat, image,
  upscaler) and empties MLX's cache before a model loads, then checks the free memory. If
  there isn't enough, you see "Not enough memory. Close other apps and try again." instead of
  a crash.
- **No crash loop:** each chat picture saves which step it's on. If the app was closed in the
  middle, the card says "Stopped — the app ran out of memory" with Retry (Retry unloads
  everything first); nothing restarts by itself.
- **Short texting replies:** at most 80 tokens (Fast) / 160 (Detailed), cut at the last full
  sentence, no "Imagine this…" narration; a photo gets a short caption. The hidden prompt
  step reads only the look, the last 4 messages and the outfit/pose (70 tokens). The photo
  card shows one line: Writing prompt… → Getting ready… → Sampling 2/8 → Finishing, without
  a typing bubble above it. Info shows the time and free memory of each stage.
- **Sizes:** one table everywhere, now with Fast sizes for SDXL (1:1 768×768, 2:3 640×960,
  3:2 960×640, 9:16 576×1024, 16:9 1024×576). The character sheet has a **Size** row with
  the same menu as Imagine. New characters and random Mia girls use 2:3 Fast.

### Follow-up picture requests (update)

- The app reads your last 3 messages for body parts, clothes, pose and view, even ones that
  didn't ask for a picture ("tits" → then "let me see" shows her chest). Newest words win.
- A new body part replaces the old view: chest → front, upper body; butt / back → from
  behind; legs → full body; feet → lower body; face / smile / eyes → close-up portrait.
  Say "same pose" / "like before" / "نفس الوضعية" to keep the old one.
- Pose and view reset to a normal selfie after 6 messages without any mention.
- When your recent messages don't say (e.g. just "let me see"), her last reply fills in
  ("I'm still in my black bra" → bra; "my chest" → chest, front view). Your words always win.
- Settings › About › Test chat prompt takes 1–3 messages in a row (yours and hers).

### Assistant chat, random characters, men (update)

- **Assistant (default chat):** "New chat" opens a normal AI assistant (sparkle avatar, no
  roleplay). The header picker lists Assistant, Mia (random), your characters, then Create
  character; "New chat" inside a character's chat starts a new chat with that character.
- **Separate models:** Settings › Chat › Assistant model (automatic = the official
  Qwen3.5-4B-MLX-4bit when installed) and Character model. Switching chats loads the right
  one through the memory manager (one model at a time).
- **Fast / Smart / Think** (Assistant only): Think turns on the model's thinking, shown
  folded as "Thought for 12s"; thinking stops at ~1,500 tokens and it answers. Smart answers
  up to 1,024 tokens, Think up to 2,048 after thinking. Temperature 0.6, top-p 0.9,
  repetition 1.05, about 8k tokens of chat.
- **Instructions and Memory:** Settings › Chat › Assistant instructions (with {date}) and
  Memory (facts you share, updated every 6 messages, editable).
- **Rich answers:** headings, bold/italic, lists, tables (scroll sideways), code blocks with
  a language label and Copy, links, Arabic right-to-left. Two follow-up suggestions appear
  under the last answer.
- **Pictures:** "create an image of…", "draw…", "make a picture of…" or the Photo chip. The
  Assistant writes the prompt itself and uses Imagine's model and settings.
- **Generate random character** (Create character): Girl | Man, fills every field like Mia
  (2:3 Fast, fixed seed), then makes the avatar with a progress ring. The avatar Generate
  button uses your own appearance and photo style (it fills the appearance first if it's
  empty), makes a new avatar each time and keeps the last 4 to pick from.
- **Men:** characters have a Gender (Woman / Man). Pictures of men use "man, male", male
  clothes (boxers, trunks, suit…), shirtless instead of topless, chest/abs/arms focus, and
  the same outfit / pose rules.

### Chat fixes: right model, whole sentences, dialect, roleplay (update)

- Assistant chats always load **Settings › Chat › Assistant model**, character chats the
  **Character model** (default: a 4B abliterated model; 3B models are fast but weaker at
  roleplay). The quick "Paris" check gives models room to think, so Qwen3.5 is no longer
  wrongly marked unsupported (old marks are cleared once; picking a model clears its mark).
- Replies that hit the token limit are cut back to the last full sentence: never a half word.
- The Assistant answers casual chat like a person texting (no headings, bold or lists, no
  suggestion chips); Markdown only for real questions, steps, comparisons or code.
- Same language only: Saudi/Gulf Arabic gets Saudi dialect (ليش، وش، أبي، كذا), no English
  words mixed into Arabic. Applies to the Assistant and characters.
- Characters follow your lead: roleplay, stories, "describe", "tell me more" or an intimate
  turn allow longer replies (~120 words Fast, ~250 Detailed). Their vibe is background only,
  and a reply that repeats an earlier phrase or emoji pattern is written again once.

### Selecting text in chat (update)

Bot replies, character bubbles and your own messages use selectable text like Notes: long-
press or double-tap a word, drag the handles, then Copy / Look Up / Translate / Share.
The long-press popup on texts is gone (Copy, Regenerate and Delete stay in the icon row under
each reply). Tap one of your messages to show a small "…" button with Copy, Edit and Delete.
Pictures keep their long-press menu.

### Free scrolling while a reply streams (update)

The chat follows new text only while you're at the bottom. Scroll up and it stops following,
even while the reply keeps coming; a round ↓ button appears (with a dot when new text
arrives) and takes you back down and follows again. Scrolling back to the bottom yourself also
turns following back on. A message you send is held near the top while the reply grows below
it, and picture cards or streaming text never make the view jump when you're reading higher up.

### Character avatars: no stale queue, closer match (update)

Each "Generate random character" or avatar "Generate" tap is a new version: avatars for
older versions are stopped or taken out of the queue right away, and the new one goes to the
front of the queue. Avatars that already finished stay in the Gallery ("Avatar · name") and
in the last-4 row. The avatar prompt puts the distinctive details first (hair, eyes, skin,
freckles, tattoos, piercings, jewellery) with extra weight, then the full appearance, gender,
age, photo style and "portrait, head and shoulders, looking at viewer, detailed face, sharp
focus". It uses the character's model, LoRA and negative rules, square at the model's normal
size (SDXL 1024, or 768 for Fast sizes), and with Fixed seed on its seed becomes the
character's seed, so chat pictures start from the same look.

### Edit / Extend working size (update)

- Edit Picture, Repaint and Extend use the full-resolution photo (up to 2048 px; the 448 px
  rule is only for photos sent to the chat vision model).
- The whole canvas is scaled to the model's best working size, keeping its shape: SDXL about
  1024×1024 (shortest side at least 768, longest at most 1536), SD 1.5 about 640×640
  (shortest at least 512). Very long or wide canvases are padded (the padding is painted
  too), never stretched. The result stays at that size.
- The Extend sheet and the size chip show "Original 640×1228 → made at 832×1216"; Info shows
  the engine and working size.
- A too-small custom size in Imagine shows a themed popup with "Use 832×1216" (or the right
  size for the shape) instead of an error; chat pictures just use a valid size.
- Not done yet: the built-in editing models (Inpaint Pro / Fooocus patch and CosXL Edit).
  See the release notes for why.

### Better Repaint / Extend + Inpaint Pro (EXPERIMENTAL)

**Standard (all MLX models):**
- Soft, differential-diffusion masks: the painted area is feathered (about 4.5 % of the shorter
  side) and each part joins in only after the steps pass its "softness", so edges blend.
- Extend fills the new area by continuing the nearest edge pixels outwards (blurred + noise)
  and keeps a little of that fill (strength 93 %), so colours and light carry on.
- After decoding, the untouched original is pasted back pixel-perfect with a feathered seam.

**Inpaint Pro (Fooocus inpaint v2.6) — experimental, SDXL MLX models:**
- Models › Image models › **Editing**: "Inpaint Pro (Fooocus)" · ~1.3 GB from Hugging Face
  lllyasviel/fooocus_inpaint (head + patch). Download with progress, swipe to delete.
- For Repaint and Extend only, the patch's packed weight changes are added to your selected
  SDXL model's UNet (layer by layer, quantized layers are de- and re-quantized), and the
  inpaint head's output is added after the UNet's first layer, as in Fooocus. Normal images
  always use a clean, unpatched UNet.
- Self-check: every patch layer must map to our UNet with the right shape; otherwise you see
  "Inpaint Pro isn't compatible yet (N layers unmatched)" and Standard is used — never a crash.
- An engine chip "Inpaint Pro | Standard" sits in the Edit chips and the Extend sheet (with a
  download icon and inline progress when not installed). Your choice is remembered.
- Info › Sent to the model shows the engine, layers patched / unmatched, the patch time, the
  working size and the time per stage.

### Edit fixes from the iPhone test (update)

- **Inpaint Pro head:** the .pth reader now reads tensors stored as views (any strides /
  offsets), pickled modules (their `_parameters`) and the old pre-1.6 (non-zip) format, for
  the head and the patch. Info shows "Inpaint Pro · head OK · patched N / unmatched M layers
  · patch time".
- **LoRA layer count:** Info's "0 of 0 layers" was a reporting bug in every SDXL path (the
  count was sent before the LoRA was attached to the UNet). Generate, Edit, Repaint and chat
  pictures did apply it. Extend's short seam pass did NOT (its LoRA files were freed before it
  ran) — fixed. The count is now sent after attaching, the same in every path.
- **Speed settings without the speed LoRA** (e.g. a Core ML model, or a LoRA that doesn't fit
  the model) are replaced by normal settings (20 steps) with a note.
- **Extend steps:** with a speed LoRA on, Extend runs its step count (e.g. 8) and the panel
  says so; otherwise at least 20. Info's "Steps run" also counts the short seam pass.
- **Preparation time:** Info lists each step before sampling (LoRA files, text encoding,
  picture + mask prep, picture encoding, UNet load, Inpaint Pro patch). The text encoding is
  reused when the prompt, negative, CLIP skip and LoRAs are unchanged, and the same picture
  isn't VAE-encoded twice.

### Reply language, photos in chat, Prompt helper (update)

- **Reply language** is decided by the app from your LATEST message (English → English,
  Arabic → Saudi Arabic; unclear → English), unless you ask for one ("reply in Arabic",
  "تكلم انجليزي"), which holds until you ask otherwise. It's the last line of the system prompt
  for the Assistant and characters (and their thinking).
- **Photos:** a reply's … › Info shows "Image sent to model: yes · 448×336 · 192 image tokens"
  (or no). If the chat model has no vision part, it says so instead of answering blindly.
  Photos are looked at without thinking.
- **Prompt helper** (wand next to Imagine's text field; long-press: Improve prompt / Realistic
  / Anime): turns any text (any language, long descriptions, casual requests, old tag prompts)
  or the attached photo into an English tag prompt for the selected model (Illustrious/NoobAI
  realistic or anime endings, Pony score tags, shorter for SD 1.5 / Core ML), a matching
  negative and a size. It uses the Character model (a vision model for photos), no thinking,
  temperature 0.3, ~200 tokens, then unloads it. The result sheet lets you edit Positive /
  Negative, pick the size, then Use (the negative is for the next picture only).
  Instructions are editable in Settings › Chat › Prompt helper instructions.
- **Auto-improve my prompts** (Settings › Generation): every Imagine prompt goes through the
  helper first; Info shows the original and the helper prompt.
- **Photo → prompt in Assistant chats:** attach a photo and ask for a prompt; the reply has
  Positive / Negative code blocks and the size, with a "Use in Imagine" button.
- Every image prompt the app writes is English (chat-picture scenes drop Arabic pieces).

### Extend / Edit memory safety (update)

- **Breadcrumbs:** each step writes "stage: X GB free" to disk as it happens (edit prep, edge
  padding, LoRA files, text encode / encoders freed, picture load, mask feathering, VAE encode
  start / done, UNet load, LoRAs applied / sampling, Inpaint Pro load / patch, sampling, decode).
  After a crash the note shows exactly where it stopped; Info lists the timings.
- **Size cap:** edits are made at most ~1.05 MP for SDXL (e.g. 704×1408 for a 1:2 canvas),
  then resampled (Lanczos) back to the full canvas size. The Extend sheet and Info show
  "Original 768×1344 → made at 704×1408 → upscaled to 768×1536".
- **Memory check:** before an edit, free memory is compared with an estimate (model + LoRAs +
  size); if it's short, the edit is made smaller automatically and you're told.
- **After a crash:** if the app was closed during an edit, the next edits use a 25 % smaller
  safe size (with a note) until one succeeds.
- Edits always encode and decode the VAE in tiles (Info shows Tiled VAE: On).
- **Inpaint Pro** is patched once per model (progress "Preparing Inpaint Pro for <model>… 40%",
  one layer at a time) and saved (Models/Editing/patched); next time the ready model is loaded
  like a normal one. Deleting Inpaint Pro deletes these too.

### Inpaint Pro prepared once + faster, truer Prompt helper (update)

**Inpaint Pro** is no longer patched while a picture is being made (that ran out of memory).
- It's prepared ONCE per SDXL model, on disk, with every other model unloaded: the patched UNet
  is written layer by layer (read the base layer → dequantize → add the patch → quantize to the
  same bits → write → free), copying unchanged layers byte for byte. Progress "Preparing Inpaint
  Pro for WAI REALISM… 40%", Cancel pauses and the next Prepare resumes; breadcrumbs every 10 %
  ("prepare layer N/M"). Start it from Models › Editing (Prepare / size / delete) or from the
  popup the first time you Repaint / Extend ("Prepare now" / "Use Standard this time").
- Repaint / Extend then load the prepared UNet INSTEAD of the normal one (never both) plus the
  small head. Deleting the model or Inpaint Pro deletes its prepared copies.

**Prompt helper:**
- Keeps your request exactly (every element as explicit tags, nothing softened), standard tags
  (1girl / 1boy / 2girls), and always ends with the style's quality tags.
- Negative = the style's standard list + ONLY what you said you don't want (no invented
  "opposites").
- Style switch "Auto | Realistic | Anime" at the top of the helper sheet (remembered; changing
  it re-writes right away). Auto follows the model (WAI REALISM → Realistic, WAI NSFW
  Illustrious / anime models → Anime). The wand's long-press menu is gone.
- Faster: Settings › Chat › Prompt helper model (automatic = the smallest uncensored model),
  ≤ 120 tokens, only the two lines, stops as soon as both are written. The helper model is
  loaded in the background when you start typing (if nothing else runs and memory allows) and
  unloaded before any picture. The composer shows "Loading helper… → Writing prompt…".

## Update: Inpaint Pro "Prepare" crash fix (safe, streamed, resumable)

- Before any graphics-library call, every patch layer is matched to the model in plain Swift
  (shapes, dtypes, bit width and group size worked out from the model file's header). A
  layer that doesn't fit is skipped and logged as "unmatched: name base [shape] patch [shape]".
  If more than 10 % don't fit, nothing is saved and a popup says
  "Inpaint Pro isn't compatible with this model (N unmatched)" with the first 5.
- 8-bit (or 4-bit) quantized layers: dequantize → add the change in float16 → quantize
  again with the same bits and group size → write weight / scales / biases. Float layers
  get the change added directly.
- The 1.3 GB patch file: only its index is read up front; each layer's bytes are read from
  disk when that layer is processed (uint8, decoded in float16).
- One layer at a time inside an autorelease pool, graphics cache limited to 64 MB (restored
  after), output written header first then appended in file order, unchanged layers
  copied in 16 MB chunks.
- Crash notes: detailed sub-steps for the first 30 layers and first 30 patched layers, then
  every 5 %.
- Under 700 MB free before a layer: stops safely with a "Preparing paused" popup; tapping
  Prepare again resumes after the last finished layer. The screen stays awake while
  preparing.

## Update: "Add from link" in Models (Hugging Face and Civitai)

- Both Models tabs start with an **Add from link** card. Paste `owner/repo`, a
  huggingface.co link (repo, `/tree/main/folder`, or a single `/blob/` or `/resolve/` file),
  or a Civitai model link (`civitai.com/models/123?modelVersionId=456`). The old Chat
  "Import from Hugging Face" card now goes through the same system.
- Before anything downloads, the app reads the file list, `config.json` / `model_index.json`,
  the Civitai metadata and the first bytes (header) of `.safetensors` files to detect:
  - SDXL / Pony / Illustrious / NoobAI or SD 1.5 checkpoints
  - LoRAs (with Civitai trigger words)
  - ESRGAN upscalers
  - compiled Core ML zips
  - MLX chat models (including vision)
  - Inpaint Pro (lllyasviel/fooocus_inpaint)
- Unsupported things (GGUF, Flux, SD3, Z-Image, video, diffusers-only folders, fp8, pickles)
  get an explanation instead of a download.
- A confirm card shows the type, base model, real size and the size after conversion
  (8-bit / 4-bit choice for SDXL). It also shows warnings for v-prediction models, low
  storage and memory, and a file list with the best iPhone file preselected.
- Downloads show size · MB/s · time left, with pause / resume. They survive an app restart
  (tap Resume), and Cancel deletes the partial files. When the download finishes, the
  model is converted automatically and appears in its section.
- Settings › Advanced › **Models**: Hugging Face token and Civitai API key, stored in the
  Keychain. They are added to requests only when the requests are made.

## Update: faster Repaint / Extend

- **CFG 1 with a speed LoRA:** when a speed LoRA is on, Repaint and Extend use CFG 1 (one
  UNet pass per step). Info shows "CFG 1 (speed LoRA)". Without a speed LoRA, your CFG is
  kept.
- **Only what's needed:**
  - Extend (one side) works on the new area plus an equal band of the picture (at least
    256 px), at its own size.
  - Repaint works on the painted area's box plus 25 % (at least 128 px), scaled to about
    1 MP for detail.
  - Both are pasted back with the soft mask, so the rest of the picture stays exactly the
    original. All-around extends and big painted areas still use the whole canvas.
  - Info shows "Processed region W×H of W×H".
- **UNet loaded once:** the Extend seam pass reuses the UNet when more than 3.5 GB is free.
- **VAE in one go:** the picture is encoded in one go when memory allows. Edits also
  decode in one go when more than 3 GB is free; tiles are used only when memory is low.
  Info shows "Tiled VAE: Off (enough memory)" or "On (low memory)".
- **LoRA fusing (skipped):**
  - The UNet must be unloaded before every decode, so a fused copy can't stay in memory
    between pictures.
  - Fusing again for each picture would cost about as much time as it saves.
  - Re-quantizing 8-bit weights would add a second rounding error.
- **Style-matched negative for edits:**
  - Anime / Illustrious models get the anime negative, and your own negative words
    without "anime" or "drawing". Realistic models get the realistic negative. "asian"
    is never added.
  - Automatic prompts on anime models end with "masterpiece, best quality, very
    aesthetic, absurdres".
- The Engine chip in Edit / Extend is hidden until Inpaint Pro is installed. Its card stays
  in Models › Editing.

## Update: "Use my PC" (ComfyUI remote engine)

- **Settings › Engine** (Simple and Advanced):
  - Choose **This iPhone | My PC | Auto**. Auto uses the PC when it answers; the check
    runs when you tap Generate and is cached for 30 s.
  - **PC address** (e.g. `100.101.102.103:8188`; Tailscale or home Wi-Fi IP).
  - **Test** reads the GPU (`/system_stats`) and the PC's model, LoRA, VAE and upscaler
    lists (`/object_info`).
  - Pick which upscaler on the PC to use.
  - **Custom workflows** (API-format .json with `{{prompt}}`, `{{negative}}`, `{{seed}}`,
    `{{width}}`, `{{height}}`, `{{steps}}`, `{{cfg}}`, `{{model}}`).
  - **Last PC error** with the full text.
- Info.plist: `NSLocalNetworkUsageDescription` and ATS `NSAllowsArbitraryLoads`, so
  plain `http://` / `ws://` reaches Tailscale `100.x` addresses.
- **Composer:**
  - The model menu gets an "On my PC" section with the PC's checkpoints; the last one is
    remembered.
  - The LoRA chip shows the PC's LoRAs (toggle + weight; speed LoRAs detected like on
    the iPhone).
  - The Send button shows a small **PC / iPhone** badge.
- **Generating:** the app builds the ComfyUI graph and sends it with `POST /prompt`:
  - New pictures: CheckpointLoaderSimple → LoraLoader (chained) → CLIPSetLastLayer
    (−CLIP skip) → 2× CLIPTextEncode → EmptyLatentImage (size table, ≤ ~1 MP) → KSampler
    → VAEDecode → SaveImage.
  - With a speed LoRA: its steps, CFG 1, `euler` + `sgm_uniform` (LCM: `lcm`). Without
    one: your steps, CFG and sampler (mapped to ComfyUI names).
  - Repaint / Extend: the picture and mask are uploaded (`/upload/image`), then
    LoadImage → VAEEncode → SetLatentNoiseMask (LoadImageMask) with denoise = strength.
    Extend uses the app's extended canvas with a feathered mask instead of
    ImagePadForOutpaint. The original is pasted back outside the mask with the soft seam.
  - Upscale: UpscaleModelLoader + ImageUpscaleWithModel.
- **Progress:** comes over `ws://<address>/ws?clientId=…` ("PC is loading the model…",
  "Sampling 5/8", and previews if ComfyUI sends them). The result is read from `/history`
  and `/view` and saved to the Gallery. Info shows "My PC · GPU", the PC model, LoRAs,
  steps, CFG, sampler · scheduler, seed, size, the time on the PC and the full prompts.
- **Stop** sends `POST /interrupt`.
- **Timeouts and errors:**
  - Connecting times out after 5 s. A job is stopped only after 5 minutes with no message
    from the PC.
  - If the PC drops: a "PC disconnected" popup with **Retry on PC / Make on iPhone**.
  - ComfyUI errors (missing model, out of memory) are shown in a popup, with the full
    text in Settings › Engine.

## Update: speed LoRA presets are defaults, never forced

- When you turn a speed LoRA on (iPhone LoRAs or the PC's), its preset is set once:
  - DMD2: 4 steps · CFG 1 · LCM
  - Hyper 8-step / 4-step: 8 / 4 steps · CFG 1 · Euler Trailing (sgm_uniform)
  - Lightning 4/8-step: 4 / 8 steps · CFG 1 · Euler Trailing
  - LCM: 6 steps · CFG 1 · LCM
  - Other speed LoRAs: the Hyper 8-step preset
- After that, your steps, CFG and sampler are used exactly, on the iPhone and the PC, for
  Generate, Repaint and Extend. Edits no longer force CFG 1, and the PC no longer forces
  the preset. Info shows the values really used (PC pictures also show whether they
  match the recommended settings).
- Settings › Generation shows "Not the recommended speed settings" with **Reset to
  recommended** next to Steps when your values differ.
- Only one speed LoRA can be on at a time: turning one on turns the other off, with a short
  note.
- Turning the speed LoRA off brings back your previous normal settings.
- LoRA badges show the preset, e.g. "Speed · 4 steps".

## Update: chat on my PC (LM Studio)

- **Settings › Engine › Chat on my PC:**
  - Chat server (default `http://100.93.241.125:1234`).
  - API key, saved in the Keychain and sent as `Authorization: Bearer …` on every request.
  - **Test** (`GET /v1/models`; a 401 shows "Wrong or missing API key").
- **Models › Chat models › On my PC:** the LM Studio models (PC icon); the last one picked
  is remembered.
- **When the chat goes to the PC:** when the engine is My PC, or Auto and the server
  answers, every chat call (replies, Assistant, picture prompts, memory, suggestions) goes
  to `POST /v1/chat/completions` with `stream: true`. The system prompts, characters,
  language rules, pictures, Stop, edit/regenerate and history all stay the same.
- **Thinking:**
  - `reasoning_content` is shown in the "Thought for Xs" row, never in the reply.
  - A **Think** chip in the chat composer turns it on or off per chat (characters off,
    Assistant on). Off sends Qwen's `/no_think` and `enable_thinking: false`.
- **Photos:** the current message's photo is sent as a base64 JPEG (≤ 1024 px).
- **8 GB GPU:**
  - Before a picture on the PC, LM Studio's chat model is unloaded
    (`POST /api/v1/models/unload`; otherwise its idle unload).
  - Before a chat right after a picture, ComfyUI frees its models (`POST /free`).
  - The status shows "Switching to image model…" / "Switching to chat model…".
- **Not reachable** (engine My PC): a "PC chat not reachable" popup with **Use iPhone
  model** (one tap, the reply is made again on the iPhone).
- **Timeouts:** 10 s to the first token when the model was just used, 90 s otherwise.
- **Info under a reply:** the engine, the model, tok/s, time to first token and thinking time.

## Update: My PC improvements

1. **Chat thinking:**
   - The Think toggle sends `enable_thinking` true or false (off also adds `/no_think` to
     the system prompt).
   - Think on uses at least 4096 tokens.
   - A reply that ends while still thinking (finish_reason "length", or reasoning but no
     answer) gets the note "Ran out of space while thinking" with **Retry without
     thinking**.
   - Character replies also show the collapsible "Thought for Xs" row.
   - Info shows Thinking on/off, thinking time, tokens and tok/s.
2. **Watchdog:**
   - No message from ComfyUI for 90 s (180 s before the first step) shows the card "Your
     PC seems stuck" with three choices:
     - **Make on iPhone:** interrupts the job, removes it from the queue, and makes the
       same job with the same seed on the iPhone.
     - **Restart ComfyUI:** `/api/manager/reboot`, then waits for `/system_stats` for up
       to 2 min and retries on the PC.
     - **Keep waiting:** checks again after 90 s.
   - Every stuck event is logged in Settings › Engine › Last PC error.
3. **Full quality:**
   - The end of a job is noticed at once from the WebSocket.
   - A quick webp/jpeg preview is shown while the ORIGINAL PNG downloads (3 retries,
     otherwise "Full quality not downloaded — Retry"). Only the original is saved and
     used everywhere.
   - **Live preview from PC:** On / Off / Auto (off on cellular or Tailscale).
   - Info shows Sent → started → finished → preview shown → original downloaded, and the
     connection.
4. **Edit sizes on My PC:** Repaint and Extend on the PC use the nearest standard size
   (SDXL table incl. Fast sizes). The result is scaled back and pasted at full resolution.
5. **Auto quality tags** (Settings › Generation, on by default):
   - Pony: `score_9, score_8_up, score_7_up` at the start, `score_4, score_5, score_6`
     in the negative.
   - Illustrious / WAI-NSFW / NoobAI / NovaAnime: `masterpiece, best quality, amazing
     quality, very aesthetic, absurdres` at the start, plus its negative list.
   - Realistic models are unchanged. Tags you already typed are never added twice.

## Update: Extend quality (no ghosting, same outfit and room)

- **Pixel-perfect original:**
  - The model gets the new area plus only a narrow 40 px band of the original as context
    (band ≈ 40 % of the new area's strength); there's no wide fade.
  - Afterwards every original pixel is pasted back exactly (iPhone and PC).
- **Prompt by direction:**
  - Framing words that contradict the new canvas are removed (portrait, head and
    shoulders, close-up, upper body, cropped, face focus).
  - The matching framing is added: down → cowboy shot (full body when the new area is
    large), up → upper body, sides → wide shot.
  - "same outfit, same clothes, consistent clothing, same background, same room" is added.
- **Auto description:** before an Extend, a vision chat model (the PC's LM Studio model or
  the iPhone vision model) describes the ORIGINAL picture as short tags (person, clothing
  colours, room, lighting). They go into the prompt and show in Info › Final prompt.
- **Speed LoRA on its preset:** Extend uses 10 steps · CFG 1.5. The negative gets "text,
  logo, letters, watermark, signature, extra objects, duplicate, ghosting, transparent
  clothing".
- **Info:** seam width, denoise in the new area and the seam band, and the auto
  description.

## Update: Extend fix on My PC (full context, soft join)

- **Full context:** the whole canvas is sent (scaled, never cropped). The mask is the new
  area plus a 48 px overlap into the original, and InpaintModelConditioning (noise_mask
  on) lets the model see all of the original.
- **Pre-fill:** the new area gets the stretched edge, strongly blurred, before encoding.
- **Colour match:** the new area's mean and contrast per channel are matched to the
  original on the overlap band.
- **Soft paste-back:** a 48 px feathered join. Outside that band the original pixels are
  unchanged.
- **Extend quality** (in the Extend editor): Fast = CFG 1 · 8 steps with a speed LoRA
  (default); Best = CFG 1.5 · 10 steps (about 2× slower).
- **Info:** context size, overlap, feather, pre-fill, colour match, denoise, Fast/Best and the
  auto description.

## Update: Cloud GPU as a second server

- **Settings › Servers** (Simple and Advanced):
  - **Active picture server** and **Active chat server**: iPhone / My PC / each Cloud GPU.
    Chat also has "Automatic" = as before.
  - Cloud GPU entries (add more any time), each with: name, address, ComfyUI port, chat base
    URL (`http://100.x.x.x:8080/v1`), optional chat API key (Keychain, sent as Bearer),
    and an on/off switch.
  - Per server: **Test connection** (ComfyUI `/system_stats` + model lists, chat
    `/v1/models`), **Clear server history** (`POST /history {"clear": true}`) and Delete.
  - "My PC" keeps its own settings in Settings › Engine.
- **Same code as My PC:** models, LoRAs, Edit/Extend, previews, watchdog. The model and
  LoRA lists, the chosen model and the connection state are kept per server. The badge,
  menus and Info show the server's name ("Cloud GPU · RTX 5090").
- **Chat on a Cloud GPU:** the same OpenAI-compatible code, sending both
  `chat_template_kwargs.enable_thinking` and `think`. The chat header lists that server's
  models.
- **Nothing left on the rented machine:** SaveImage becomes PreviewImage (temp), uploads
  use type `temp` (LoadImage reads `name [temp]`), and each job is deleted from the history
  after download.
- **Offline:** a "Cloud GPU offline" popup with **Use My PC / Edit address / Use iPhone**
  (pictures and chat). Connecting times out after 5 s.
- **Cost reminder:** "Your rented GPU is still running…" after N idle minutes (default 20;
  can be turned off).
- **Info:** the server, its GPU and the time, on pictures and chat replies.

## Update: chat text + character picture at the same time

- **One request:**
  - Character chats tell the model to start a reply with a hidden line when a picture fits:
    `<pic mode="edit">instruction</pic>` (same person, outfit and place; only the pose,
    angle or expression changes) or `<pic mode="new">tags</pic>`.
  - The app removes that line from the text and starts the picture as soon as it closes,
    while the text keeps streaming. No `<pic>` line, no picture.
  - The 📷 chip / "show me…" makes the line mandatory for that reply.
- **Engines:**
  - **Qwen Image Edit** (when the server has `TextEncodeQwenImageEdit*`, a `qwen_image`
    diffusion model, its text encoder and VAE) edits the PREVIOUS chat picture, which is
    uploaded as temp. It keeps the same size, using the Lightning 4-step LoRA (CFG 1)
    when present.
  - Otherwise **SDXL**: appearance + outfit + the tags (edit = scene-state tags +
    instruction) + quality tags, with a fixed seed per character.
  - A failed Qwen edit retries once on SDXL and is logged.
  - The engine can be set per chat: Auto / SDXL only / Qwen edit only.
- **Scene state** per chat (outfit, location, time of day, last picture) is updated from each
  `<pic new>` line.
- **IP-Adapter:** if the server has the nodes, the character's avatar is used as a face
  reference (weight 0.6).
- **Fast preset** for SDXL chat pictures: a DMD2 / Hyper speed LoRA with its steps / CFG,
  832×1216 or 1216×832 (wide framings).
- **Timing:**
  - "Taking picture…" shows under the reply right away.
  - With iPhone chat and iPhone pictures, the picture starts after the reply (shared
    memory).
  - A new message never cancels a running picture.
  - One-time note when chat and pictures share the 8 GB My PC.
- **Chat menu:** Pictures in this chat (Off / When I ask / Every reply) and Picture engine.
- **Info:** the `<pic>` line, edit/new, the engine, the scene state, and when the picture
  started.
- **Names as addresses:** any server address can be a Tailscale name ("vast-5090",
  "…ts.net"). It is resolved fresh on each connect, and Test shows "name → IP". Servers
  also show "Qwen edit" and "IP-Adapter" availability.

## Update: reasoning_effort for the Think switch

- Every `/v1/chat/completions` request now also sends `"reasoning_effort": "none"`
  (Think off) or `"medium"` (Think on). Ollama on the Cloud GPU listens to this.
  `chat_template_kwargs` and (for Cloud GPU) `think` are still sent too.
- A `reasoning` / `reasoning_content` field is never shown as the reply, only in the
  "Thought for Xs" bubble.
- Info on chat replies shows the reasoning_effort that was sent.

## Update: Qwen Image 2.1 Turbo edit engine (replaces the old Qwen edit)

- **Detection:** Qwen 2.1 counts as available only if the server has
  `TextEncodeQwenImage21` + `QwenImage21Cache` and these files: UNET `qwen_image_2.1_turbo*`,
  CLIP `qwen3vl_8b*` (int8 preferred) and VAE `qwen_image_2.1_vae*`. The old
  `TextEncodeQwenImageEdit*` nodes are never used. Test shows "Qwen 2.1 edit: available /
  not installed".
- **Workflow (the tested one):** LoadImage (previous picture, uploaded as temp) → UNETLoader
  → QwenImage21Cache; CLIPLoader (qwen_image), VAELoader; TextEncodeQwenImage21 (resolution
  0 = same size) → RandomNoise, KSamplerSelect euler, ManualSigmas (8 values), CFGGuider
  cfg 1 → SamplerCustomAdvanced → VAEDecode → PreviewImage. There are no prompt-enhancer
  nodes.
- **Face:** with a character avatar, it is uploaded as `images.image_2` and the instruction
  starts with "Edit <image1>. Keep the person's face and identity exactly as in <image2>."
- **Where it's used:**
  - Character chat `<pic mode="edit">` (with a previous picture).
  - A new **Qwen edit** chip in Edit Picture: the prompt becomes the instruction, no mask.
  - A failed Qwen job retries once with SDXL and is logged.
- **Info:** engine "Qwen Image 2.1 Turbo", the instruction sent, the references (previous
  picture, avatar yes/no), the seed and the time.

## Update: Cloud GPU + chat picture fixes

- **Quality on a server** (Simple › Quality):
  - The server uses its own presets and never the iPhone's LoRA switches.
  - Fast = DMD2 (4 steps · CFG 1 · lcm · sgm_uniform), or Hyper (8 · CFG 1 · euler ·
    sgm_uniform).
  - Very Low 10 / Low 15 / Medium 22 / High 30 / Ultra 30 + hi-res (1.5× latent, second
    pass at 0.35), with no speed LoRA and the family's CFG / sampler (Illustrious/WAI 5 ·
    euler_ancestral · normal; Pony 7 · euler_ancestral; realistic 5 · dpmpp_2m · karras).
  - Times come from the last real jobs on that server. Advanced manual values still
    override.
- **Labels and icons:** server names and icons everywhere ("SDXL · Cloud GPU", "Cloud
  LoRA", "LoRAs on Cloud GPU", "On Cloud GPU · Ollama"; a cloud icon for Cloud GPU, a
  monitor for My PC). In Models › Editing, Inpaint Pro is marked "iPhone", with rows
  "Inpaint patch / Qwen 2.1 edit: installed on …".
- **Qwen Image 2.1 Turbo** as a server model (edit + generate):
  - Text-to-image uses the tested graph without image inputs plus an EmptyLatentImage
    (Shape, Images batch), 8 manual-sigma steps, euler, CFG 1.
  - The chat menu has "Picture model for new pictures: SDXL / Qwen 2.1".
- **Batches:** Images > 1 on a server is ONE job with batch_size; each image is saved with
  "batch k of n" in Info.
- **Chat pictures:**
  - The pose / view comes only from the current `<pic>` line. New pictures default to
    front view, looking at viewer, face visible, cowboy shot.
  - The from-behind negative is added only when this `<pic>` line asks for it.
  - The chat model is told the last picture's view, and how to handle "turn around".
- **Qwen face reference:** the avatar is cut to head and neck (Vision face detection). The
  instruction says to use image2 only for the face and keep the clothes, body, room and
  lighting from image1.
- **Qwen Info:** Qwen settings only (no SDXL model, CLIP skip or SDXL prompt / negative).
- **Timing in Info:** waiting in queue, loading models, then sampling.

## Update: chat picture speed (less "Getting ready")

- **Info › Time › Getting ready:** server check, avatar crop, picture / avatar uploads,
  building the workflow and sending the job are timed separately. The placeholder shows
  the current step ("Checking server…", "Uploading picture…", "Building workflow…",
  "Sending job…").
- **No repeated slow work:**
  - `/object_info` and the model / LoRA lists are cached per server (refreshed on Test
    connection, after a missing node / model error, or every 30 min); the Auto check only
    calls `/system_stats`.
  - The avatar's head crop is made once per character and uploaded once per server
    session.
  - The previous chat picture is loaded straight from ComfyUI's temp folder (`name
    [temp]`). It is uploaded only when it isn't there, as a JPEG (q92, its own size).
  - Uploads run at the same time.
  - The 8 GB model swap (unload chat / `/free`) is skipped for a Cloud GPU.
- **Seeds:** "Same seed for the first picture": the character's seed is used only for the
  first picture of a chat; later pictures get new random seeds. Info shows the seed.
- **Warm-up:** after Test connection, or when a character chat opens with the Cloud GPU
  active, a tiny SDXL + Qwen 2.1 job (1 step, 256×256, thrown away) loads the models in
  the background. The chat header shows "Warming up Cloud GPU…" and sending is never
  blocked.

## Update: chat pictures (edit / remix / new), chat history select, Z-Image & Krea

- **Pictures in chat** (chat menu, per chat): "SDXL only (fast)" (default) or "SDXL + Qwen
  edits (slower when switching)", with the note "Switching between SDXL and Qwen reloads
  the model (~20 s on a 32 GB GPU)." Chat pictures always use the server's SDXL checkpoint
  (Imagine's server model when it's a checkpoint, else the last SDXL picked there), never
  Qwen / Z-Image / Krea text-to-image. This fixes "new picture made with Qwen while Info
  said SDXL".
- **Three modes in the `<pic>` line:** `edit` (small non-explicit change: SDXL img2img from
  the previous picture at the character's Edit strength 0.3–0.6, default 0.45; or Qwen 2.1
  edit with "SDXL + Qwen edits"), `remix` (same pose / place / framing, clothing changed:
  SDXL img2img, Remix strength 0.4–0.8, default 0.6, same size), `new` (SDXL text-to-image;
  appearance → act / position → camera / POV → outfit / place → quality tags). SDXL lines
  are short Danbooru tags; Qwen edit lines one natural sentence. The app switches
  automatically: a sexual act or position (in the `<pic>` line or your message) → new;
  undressing / nudity in the same pose → remix. Explicit content never goes to Qwen.
- **Face:** a Qwen edit whose previous picture shows a face gets no avatar ("Edit <image1>.
  Keep the same person, face, hair and body exactly as in <image1>."); the avatar face crop
  is image_2 only when it doesn't.
- **Warm-up / queue:** only the engines the chat uses are warmed up. Before a real picture,
  waiting warm-ups are removed from ComfyUI's queue and a running warm-up for another
  engine is interrupted. A newer chat picture drops an older one of the same chat that
  hasn't started.
- **Timing:** the WebSocket is open before the job is sent. "Waiting in queue" = sent →
  execution_start, "Loading models" = execution_start → first sampler step; over 3 s Info
  says "Model was reloaded (engine switched)". "Ahead in queue: N" from GET /queue.
- **Info** for chat pictures: mode and why (model / auto switch), engine actually used,
  references (previous picture / avatar / none), denoise, seed; the Mode row says Edit for
  edits.
- **Chat history:** Select → tap chats to check them, Select all / Cancel, "Delete (N)" with
  one confirmation. Deleting a chat also deletes its chat pictures you didn't save (Save →
  Photos) and that no other chat shows.
- **Z-Image Turbo / Krea 2 Turbo** (Cloud GPU, Imagine text-to-image only): listed when their
  files are on the server, with recommended settings; natural-sentence prompt, no negative;
  missing nodes show "This server's ComfyUI doesn't have <node>; update ComfyUI".

## Update: chat server, one engine, chat picture settings, sizes, Cloud upscale, storage

- **Chat server:** a picked chat model remembers its server. Every message, with Think on or
  off, goes to that model's server, chosen at the moment of sending: Cloud GPU = Ollama at
  `http://<cloud address>:11434/v1/chat/completions` (no LM Studio token), PC = LM Studio.
  Think off sends `"reasoning_effort":"none"`; Think on leaves it out. Errors name the
  server and address that were tried. The "warm model" short timeout only counts after a
  reply really finished. Settings › Servers › Test also checks chat (`GET /api/version` on
  11434): "Pictures: OK · Chat: OK". Info under a reply shows "Chat server: … · address"
  and "Think: on/off".
- **One model at a time:** the model menu lists every server's models (My PC and each Cloud
  GPU) and the phone models; only the selected one is checked. Picking a phone model makes
  the phone the engine; picking a server model makes that server the engine. LoRA chips,
  the Settings header ("model · engine") and Info follow it. Settings are saved per model.
- **Chat picture settings** (Edit character, and per chat in the chat menu, overriding the
  character): SDXL (steps, CFG, sampler, scheduler, size, speed LoRA + strength, edit / remix
  denoise, Edit from, hires fix scale / steps / denoise, CLIP skip, negative, face reference
  + weight) and Qwen (steps, CFG, sampler, sigmas or scheduler, resolution, seed mode).
  Nothing is forced; unusual combinations show a warning. Each value shows its recommended
  value; "Reset to recommended" per group. New defaults: SDXL 28 steps, CFG 5.5,
  euler_ancestral / normal, no speed LoRA, hires ×1.5 · 12 steps · 0.35, face reference 0.7,
  remix 0.75; Qwen 8 steps, manual turbo sigmas, CFG 1, euler.
- **Chat pictures:** every SDXL chat picture uses IP-Adapter Face (PLUS FACE) from the
  avatar's face crop (Info says "not installed on server" when the nodes / files are
  missing). Turning around, other poses and fully nude → mode new with the face reference,
  keeping place, outfit state and framing. The picture now starts when the reply is written
  and matches it (new place → new; clothes the reply names; no nudity it doesn't describe).
  Outfit state per chat, with negative tags for removed clothes. Edits use the
  full-quality original, uploaded as PNG, scaled to SDXL's base size, then hires fix.
- **Sizes:** on a server, the size menu shows only the selected model's sizes: SDXL "Full
  quality" (e.g. 2:3 · 832×1216 → 1248×1824 with hires fix) and "Fast"; Qwen, Z-Image and
  Krea native sizes.
- **Recommended model / LoRA settings** (Settings › Generation, below Seed): built-in table
  first, then Civitai (phone models by file fingerprint, server models by name, the match
  you pick is remembered). Shown in a sheet with the source; Apply / Undo.
- **Characters…** (chat header menu): swipe to delete, or Select → Select all / Cancel →
  "Delete (N)" with one confirmation.
- **Upscale on the Cloud GPU:** original PNG → the server's upscale model (default
  RealESRGAN_x4plus) → ImageScaleBy to 2× / 4×, optional "Upscale + refine" (SDXL img2img
  0.3, tiled VAE). Info: "Upscaled on: Cloud GPU · model · ×4 · time". The iPhone upscaler
  is used only when the phone is the engine or the server can't be reached (with a note).
- **GitHub storage:** only the .ipa files are uploaded, kept 1 day; no build log artifact
  (the log's end is printed on failure); one package cache per branch.

## Update: .ipa as a GitHub Release

The Actions artifact storage was full, so the workflow no longer uploads artifacts. Each
build deletes the previous "latest" release and its tag, then publishes the new .ipa files as
the "latest" release ("Latest build <date> <commit>", notes = the commit message). Release
files don't count against the Actions storage, and only one release ever exists.

## Update: video with sound (Cloud GPU, LTX-2.5)

- **Animate** (chat pictures: the small "Animate" pill or long-press; Gallery: long-press or
  the viewer's "…" menu). Greyed "Needs Cloud GPU" without one. The sheet has the prompt
  (empty = automatic), "Write prompt" (turns a short idea into LTX's step-by-step format),
  duration, sound and quality, then "Make video".
- The workflow is the tested LTX-2.5 graph (same node ids), built in code. Before sending,
  the app checks the Cloud GPU's /object_info for every node and model file and names what's
  missing.
- **Empty prompt:** the Cloud GPU's chat model looks at the picture (plus the character and
  the last chat messages) and writes 3–6 sentences: what happens first, next and at the
  end, the camera, then the sounds. Info says "Prompt: automatic". Setting "When prompt is
  empty": write it / LTX prompt enhancer / no prompt; if no chat model answers, the LTX
  enhancer is used.
- **Memory:** the prompt is written first, then the chat model is unloaded (Ollama
  keep_alive 0). After the last video ComfyUI frees its models (/free) and the chat model
  is loaded again (keep_alive -1). Chat messages wait meanwhile and the header shows
  "<name> is recording a video…". One video at a time; others wait in a queue.
- **In chat:** asking for a video makes the character add a hidden <vid> line. The first
  frame is the last chat picture, or the new picture of that reply when the scene changes.
  "Continue" / "keep going" right after a video extends it (<vid mode="extend">).
- **Video bubble:** progress (stage 1 / stage 2 / decoding, elapsed time, place in the
  queue), then a muted loop. Tap for full screen with sound. Long-press: Save to Photos,
  Share, Make another, Extend, Undo extend, Info, Delete. The Gallery shows videos in a row
  at the top with a play icon and their length.
- **Extend:** the exact last frame (AVAssetImageGenerator, zero tolerance) is uploaded as
  PNG and animated with first-frame strength 0.9, keeping the original's size, fps, seed
  mode and sound. The phone joins the clips (the new clip's first frame is dropped; 0.15 s
  audio fade). The previous version is kept for "Undo extend". Info lists every part.
- **Settings:** Settings › Servers › Video (global) and Edit character › Video (own
  settings): duration, fps, quality (0.5 / 0.9 / 1.2 MP), sound, first-frame and extend
  strength, seed, empty-prompt mode, plus advanced sampler, negative prompt and both sigma
  lists, with "Reset to recommended".

## Update: video feedback, prompt helper, picture quality, settings priority

- **Video:** "Make video" closes the sheet at once; a card with the blurred first frame shows
  the stage (Writing prompt / Waiting in queue (N ahead) / Unloading chat model / Stage 1 /
  Stage 2 / Decoding / Downloading), a bar, elapsed time and Cancel — in the chat, at the
  top of the Imagine feed and in the Gallery. "Video ready · View" when it's done.
  Finished videos are in the Imagine feed (mixed with pictures, newest first). They open in
  the same viewer as pictures (swipe between items; tap hides the bars; swipe down closes;
  play / pause, scrubber, sound on/off; bar: Info, Share, Save, Extend, Another, Animate,
  Delete).
- **Improve my video prompt** (default on): the chat model rewrites your prompt with the
  first frame into LTX's step-by-step format and judges the motion. **First-frame strength
  Auto**: small motion 0.7, big 0.45. Info shows "Your prompt", "Prompt sent" and why that
  strength was used.
- **Prompt helper (wand)** next to the Imagine prompt and in the Animate sheet: ONE rewritten
  positive prompt for the selected model (tags for Illustrious / anime, sentences + key tags
  for realistic SDXL, natural sentences for Qwen / Z-Image / Krea, step-by-step for video),
  with Undo. "Auto-improve my prompts" now uses these rules; Info shows "Your words" and
  "Prompt sent".
- **Pictures:** hires fix in pixel space (4x-UltraSharp, else RealESRGAN_x4plus → exact size →
  second pass, seed + 1) or latent; SDXL fp16-fix VAE ("sdxl.vae.safetensors") for every
  decode / encode; an almost-black picture is made once more (fp16-fix VAE + tiled
  decode), and if still black there's an error; default negative for realistic models.
  Settings › Hires fix (Cloud GPU / My PC).
- **Chat pictures:** acts with the user get pov, 1boy, male pov, the body part and a fitting
  camera (no conflicting framing); the character's name / nickname is never a tag;
  recommended values by model family (realistic: CLIP skip 1, CFG 4, dpmpp_2m_sde karras,
  30 steps, face 0.45; Illustrious: CLIP skip 2, CFG 5.5, euler_ancestral, 28 steps); a picture
  is always sent when asked.
- **Settings priority:** this chat's changes > the character's Chat picture settings >
  Imagine settings — also for Retry / Regenerate. Info shows where each value came from.
- **Display:** chat, feed and Gallery thumbnails are made from the original with
  high-quality scaling; Info shows "Shown: original W×H"; the viewer zooms to 4×.
- **Keyboard:** a keyboard-down button above the keyboard on every text field; scrolling or
  tapping an empty area hides it.

## Update: video LoRAs

- **Video LoRAs** (Animate sheet, Settings › Video, and Edit character › Video › "Default
  video LoRAs"): the LoRA files on the Cloud GPU, each with on/off and a strength
  (0.0–1.5, default 0.5).
- Each LoRA that's on is chained after the video model (LoraLoaderModelOnly after
  "398:384"), and the last one feeds both LTXVDualCFGGuider nodes ("398:388" / "398:391").
- The server check names a missing LoRA file or node. Info lists each LoRA used and its
  strength. Chat videos use the character's video settings, including their LoRAs.

## Update: Wan 2.2 video (default) + LTX-2.5, progress card, keyboard

- **Video model:** "Wan 2.2 · better motion (default)" or "LTX-2.5 · with sound", in the
  Animate sheet (your last choice is remembered), Settings › Video and per character.
  Chat <vid> videos use the character's model. Sound only exists with LTX.
- **Wan 2.2:** the tested workflow (two 14B models, Lightning LoRAs, ModelSamplingSD3,
  WanImageToVideo 480×832 / 832×480 / 640×640, a motion stage and a detail stage with
  KSamplerAdvanced, 16 fps). Settings: total steps 8, split 4, motion CFG 3.5, detail CFG 1,
  shift 8, "Lightning on motion stage" 0.0, negative, plus a "Fast mode" preset. Nothing is
  locked.
  - One run is 5 s; 10 or 15 s are made in parts from the last frame and joined on the
    phone ("Part 1/2").
  - Prompts are rewritten step by step without sounds, with big movements spelled out.
    "nsfwsks, " is added first when a NSFW LoRA is on.
  - The chat model is unloaded / reloaded around the video, like LTX.
- **Video LoRAs:** only the selected model's LoRAs are listed; high + low pairs are one row
  (e.g. "NSFW-22 (high + low)", default 0.9 for Wan, 0.5 for LTX). Picture LoRAs and the
  Lightning LoRAs aren't listed; unknown files are under "Other (may not work)".
- **Progress card** (feed, chat, Gallery): the step (Writing prompt / Waiting in queue (N
  ahead) / Unloading chat model / Loading video model / Motion stage 3/4 / Detail stage /
  Stage 1 / Stage 2 / Decoding / Downloading / Part 1/2), a bar from the websocket's
  progress and executing messages, the live time, the model and length, and Cancel. Cancel
  deletes a waiting job from the queue or interrupts a running one. Without the websocket,
  /queue is read every 2 s.
- **Keyboard:** in the chat and Imagine composers, a small round chevron button hides the
  keyboard. Scrolling down or tapping outside a field hides it too. Sheets have a plain
  "Done" button above the keyboard.

## Update: faster videos, Wan controls, picture families, best settings, characters

- **Video speed:**
  - Before each video, every model in Ollama's /api/ps is unloaded and /api/ps is checked
    until it's empty (at most 20 s).
  - While a video is queued or running, nothing talks to Ollama (chat replies, prompt helper,
    character writing) and no picture starts; they wait ("Waiting for the video to
    finish…") and run after.
  - The video models stay cached. /free with free_memory is never used. After the last
    video, /free {"unload_models": true} runs only when something is waiting, and the chat
    model loads with the next message ("Loading chat…").
  - Info shows the time per stage. The Animate sheet shows the average of your last 3 runs
    for the same model, quality and duration.
- **Wan 2.2 = same controls as LTX:** Video model, Duration, Quality (Fast / Default / High),
  Improve my video prompt, Seed, Empty prompt, Video LoRAs.
  - Wan presets: Fast 4 / 2 with Lightning 1.0; Default 6 / 3; High 8 / 4. Changing a value
    by hand shows "Custom".
  - Wan has no sound; its duration is recommended at 5 s.
- **Video LoRAs:**
  - The list is read from the Cloud GPU each time the sheet or settings open, with
    subfolders (wan/, ltx/). High + low files are one row.
  - Each row's "⋯" menu sets "Use for: Wan / LTX / Pictures / Hide". Video LoRAs never show
    in the picture LoRA list.
  - Trigger words (NSFW-22 → "nsfwsks", others from Find best settings) are added to the
    prompt and listed in Info.
- **Picture families** (Illustrious anime / Illustrious realism / Illustrious / Pony / SDXL
  photo):
  - Illustrious: the face reference is off unless turned on by hand. Then: weight 0.35, end
    at 60 % of the steps, "ease in-out".
  - Hires upscaler per family: anime RealESRGAN_x4plus_anime_6B (denoise 0.4), realism
    RealESRGAN_x4plus (0.4), photo 4x-UltraSharp (0.35). A missing upscaler falls back to
    RealESRGAN_x4plus and Info says so.
  - The family's quality words are added (Illustrious never gets the photo words), and
    Illustrious pictures are at least ~1 MP before hires.
  - Info shows the family, the face reference and why, and the upscaler.
- **Find best settings** (below Seed, and for LoRAs):
  - Civitai: built-in ids, else an exact file-name match, else the top 3 to choose from.
  - Values come from the creator's text first, then the creator's own pictures (most
    common / median), then the family defaults. Each value shows its source. Apply / Undo /
    Search again. Cached for 7 days.
  - Settings › Servers has fields for a Civitai API key and a Brave Search key.
  - "Use best settings when I switch models" is on by default.
  - Chat pictures use the character's model and its best settings.
- **Characters:**
  - Style (Realistic → Lustify Endgame, Anime → waiIllustriousSDXL_v170) at the top.
  - The age button cycles Number / Auto / Off; Off writes no age.
  - "Randomize" keeps what you typed and completes the rest, with vibe chips and an Idea
    box.
  - The smart writer is the Cloud GPU chat model (JSON, temperature 1.0). It gets a random
    starter, avoids the last 30 characters, can use optional web ideas, and retries once if
    the result is generic.
  - Casting-sheet looks and photoshoot / anime avatar prompts. 4 avatar options in a 2×2
    grid; the one you keep gets the hires fix.
- **Size menu:** five ratio icons, Full quality | Fast, and the result line. The chip shows ⚡
  for Fast sizes.
- **Gallery / viewer:**
  - Select works for videos too (Save puts them in Photos as videos).
  - Videos zoom: pinch up to 4×, drag, double-tap.
  - The picture viewer bar has Animate after Edit.
