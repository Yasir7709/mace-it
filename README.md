# Lumina — offline AI images on your iPhone

Lumina is an iPhone app (iOS 18+) for making images with Stable Diffusion 1.5 models
that run **100% on the phone**. Nothing is uploaded anywhere.

> **Current version: Phase 2.** Real on-device generation works with **Core ML**
> models (text-to-image and Edit Picture). Single-file `.safetensors` (MLX) models
> can be imported but still make placeholder images until Phase 3. The built-in
> **Preview** engine (test images, no model) is still there for testing.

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
4. Click the finished run, scroll to **Artifacts**, and download **Lumina-ipa**.
   Unzip it. Inside are two files:
   - `Lumina.ipa` — use this one first. Works with any Apple ID.
   - `Lumina-memory-entitlement.ipa` — same app, but also asks iOS for extra memory.
     Try it later; if the install fails with an "entitlement" error, use `Lumina.ipa`.

If the build fails (red ✗), click the failed step to read why, or download the
`build-log` artifact.

## 3. Install on your iPhone from Windows (Sideloadly)

1. Install **iTunes** and **iCloud** for Windows from Apple's website
   (the *non*-Microsoft-Store versions if possible — Sideloadly's site links them).
2. Download **Sideloadly** from <https://sideloadly.io> and install it.
3. Connect the iPhone with a USB cable. Unlock it and tap **Trust this computer**.
4. Open Sideloadly. Drag `Lumina.ipa` into the window, enter your Apple ID email,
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
  Download single-file `.safetensors` checkpoints (for MLX, Phase 3).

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
3. In Lumina: **Models → Import File →** pick the zip. Unzipping a 1–2.5 GB file takes
     a minute and needs about twice that much free space.

A Core ML model must contain `TextEncoder.mlmodelc`, `Unet.mlmodelc` (or
`UnetChunk1.mlmodelc` + `UnetChunk2.mlmodelc`), `VAEDecoder.mlmodelc`, `vocab.json`
and `merges.txt`. `VAEEncoder.mlmodelc` is optional but needed for **Edit Picture**.
If something is missing, Lumina tells you which file.

Never use `.ckpt` files: they can contain unsafe code, and Lumina refuses them.

**Importing:**

1. Download the file on your iPhone (Safari saves to **Files → Downloads**), or copy it
   from your PC to iCloud Drive.
2. In Lumina, tap the **menu button** (top-left ☰) or the **Models** tab →
   **Import File**, then pick the file. Several files at once work too.
3. Lumina reads just the file's header to check it. SD 1.5 checkpoints go to
   *Base Models*; SD 1.5 LoRAs go to *LoRAs*. SDXL, SD 2.x, SD3 and Flux files are
   refused with a message saying what they are.
4. Tap a model to select it (✓). Swipe left to delete.

Tip: you can copy a model into **Files → On My iPhone → Lumina** first, then pick it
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
- **Sliders button / ⚙︎:** Steps, CFG, size, sampler, batch (1–2), negative prompt,
  seed (-1 = random), CLIP skip, tiled VAE, memory options, storage and Clear cache.
- **Tap an image:** Save to Photos, Share, Remix (same prompt + settings, new seed),
  Edit (use it as the starting picture), Info (all settings). Pinch to zoom,
  swipe for the next one.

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
  not Core ML models. (Applied in Phase 4.)
- **Core ML models make one size only** (the size they were built for, usually
  512×512), and only offer the DPM++ 2M and PNDM samplers. The first image after
  loading a Core ML model can take a minute while iOS prepares it for the Neural Engine.
- **MLX (.safetensors) models still make placeholder images** until Phase 3.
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
Engines/MLX/                 placeholder for Phase 3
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
