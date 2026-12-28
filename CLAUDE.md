# Mace it AI Offline — rules for every task

Native iOS app (Swift 5 language mode, SwiftUI, iOS 18), generated from `project.yml` (XcodeGen).
Built ONLY by GitHub Actions with **Xcode 26** (26.6 on the macos-26 runner; App Store Connect needs the iOS 26 SDK) (`.github/workflows/build-ios.yml`); every build
replaces the GitHub Release **"latest"** with the new .ipa files. The owner has no Mac and doesn't
code: it must compile on the first try. Update the app, never rewrite it; README stays one line.

## App structure (app/)

- `App/` — app entry, `GenerationController` (picture queue, phone engines) and
  `GenerationController+PC` (ComfyUI jobs: plan, run, preview-first download, Info, avatar batch).
- `Engines/Remote/` — `ComfyClient` (HTTP + /ws), `ComfyWorkflow` (SDXL/Qwen/Z-Image graphs, hires,
  inpaint), `PCLink` (active server, lists, models), `RemoteServers` (Cloud GPUs), `ServerCleanup`
  (privacy delete), `ServerEngines` (warm-ups), `BigGPUMode` (≥ 80 GB VRAM).
- `Engines/Video/` — `VideoController` (queue, stages, timing), `WanWorkflow`, `LTXWorkflow`,
  `VideoPromptWriter` (chat model writes video prompts), `OllamaGate` (Ollama order / VRAM / retry).
- `Engines/MLX`, `CoreML`, `Upscaler` — on-phone SD 1.5 / SDXL / upscaler engines.
- `Chat/` — `ChatController` (chat, scene pictures, avatars, video from chat), `PCChat` (LM Studio
  SSE; Cloud GPU via `OllamaChat` = native /api/chat), `ScenePicture*` (<pic> lines), `CharacterWriter`,
  `CharacterStyle`, `ChatPictureConfig`, `PromptRewriter`, `WebIdeas`, `Qwen35/` (on-phone LLM).
- `Models/` — imports, Civitai, `BestSettings` (Find best settings finder + 7-day cache).
- `Settings/` — `GenerationSettings`, `PromptBuilder`, `PictureFamily`, `ServerImageSettings`, sizes.
- `Storage/` — `GalleryStore` (+ `FullFiles` pending set), Keychain, PhotoLibrary, paths.
- `UI/` — all screens; `ThemedComponents.swift` = the design system; `UI/Chat/` chat screens.

## Cloud GPU setup

- Tailscale host `vast-5090`: ComfyUI on port **18188**, Ollama on **11434** (chat + helpers).
- Pictures: SDXL families (Illustrious anime/realism, Pony, SDXL photo; Lustify Endgame for
  Realistic characters, waiIllustriousSDXL_v170 for Anime) and natural-language models (Qwen Image
  2.1 / edit, Z-Image Turbo, Krea). Hires ×1.5 per family upscaler; fp16-fix VAE; face IP-Adapter.
- Videos: **Wan 2.2** (default, 5 s parts from the last frame, joined on the phone, LoRAs on
  high/low branches) and **LTX** (with sound). The chat model writes the prompt first.
- Privacy: after every job the files, uploads and history are deleted (`/mace/delete` add-on,
  404 = not installed → history/queue delete only). Server files are never reused.
- Chat Info (Cloud): load time, prompt tokens, reading / writing tokens/s, GPU/CPU split, total;
  "Server reads the prompt slowly" under 200 tokens/s.

## Decided rules

- Fix A: Ollama requests go through `OllamaGate` (one at a time, chat model fully on GPU,
  `num_gpu 999`, ComfyUI /free until 21 GB free). Retry once ONLY on connection or memory errors
  ("out of memory", "CUDA", "failed to allocate"); never after a timeout.
- Fix B: the video prompt has a source + fallback (never empty). Fix C: preview (webp 85) first,
  the full PNG replaces it in place (same Gallery item, also on Retry). Fix D: natural-language
  models get the user's words only — no tags, quality or style words, weights stripped, no hires.
  Fix E: Find best settings matches the exact file on Civitai (up to 5 pages to pick).
- Big GPU mode (vram_total ≥ 80 GB): nothing is unloaded or freed, chat and ComfyUI run at the
  same time, no waiting on videos. Below 80 GB fix A stays exactly. Shown in Settings › Servers.
- Avatars: 4 options in ONE job (batch 4, one seed), previews shown together; the picked one
  gets the hires fix; "More" = a new job.
- Characters are adults only (18+): keep `ChatPrompts.mentionsMinor` and `safetyNegative`.
  Style Realistic/Anime picks the server model; age mode number/auto/off.
- Find best settings: creator's text → creator's pictures → family defaults; auto-apply on model
  switch (default on); Civitai / Brave keys in the Keychain.
- Never put the user's personal data in requests; API keys only in the Keychain.
- Imagine edits (Edit / Extend / img2img) go by the selected model's family (`App/PCEditRoute.swift`):
  SDXL = checkpoint, Qwen = Qwen edit (no mask), Z-Image / Krea = own loaders (`TurboEdit.swift`,
  picture's own size rounded to 64). Can't edit → "<model> can't edit pictures — using <fallback>"
  (Qwen edit, else last SDXL). Every graph's model names are checked against the server lists
  (`ComfyModelCheck`) before sending; ComfyUI "not in [...]" errors are rewritten with the name.
- "app fix" = developer control panel (code 4488). Everything a job uses lives in `RulesStore`
  (`RuleDefaults` + `RuleDefaultsDev`), 9 sections, search, edited dot, Reset, Export/Import.
  Built-in constants/lists became `static var X { RulesStore.shared… }` (lists keep `XBuiltIn`).
  Final prompt templates per family (`DevPromptTemplates`, originals "{prompt}"/"{negative}" = no
  change); chat model overrides (`DevChatOverrides`); workflow JSON per job kind (`DevJobs.prepare`,
  {{placeholders}}, originals saved in DevOriginals); Preview (`DevPreviewBuilder` = real planner,
  nothing sent); Info › Edit & resend (`SentJobStore` keeps graph + uploads per item, `DevResend`).
  New defaults must reproduce the old output exactly. Adults-only rules stay hard-coded.
- Removed from the server (Dec 2026): Krea 2 (TurboModel is Z-Image only; old Krea picks migrate once,
  `App/RemovedModels.swift`), DMD2 / Hyper speed LoRAs (menu shows only files on the server), server
  Fooocus inpaint (server masked edits = InpaintModelConditioning; the iPhone Inpaint Pro stays), LTX
  Oral Suite (video LoRAs not on the server are dropped at job start). Default Cloud chat model:
  `PCChat.defaultCloudModel` (Huihui Qwen3.8 27B UD-Q8_K_XL).
- Keyboard: ONE themed "Done" pill in its own 48pt row = the field's inputAccessoryView, set on every
  UITextField/UITextView begin-editing (`KeyboardDoneOverlay`), so iOS pushes content up by the row.
  Never on the chat message bar (`chatFieldFocused`, set by ChatComposer; swipe/tap messages hides it).
- Bundle ID `com.yalblowi.maceit` (was com.example.lumina). `.github/workflows/testflight.yml` =
  signed archive (ASC API key secrets, automatic signing, build number = run number) → export
  app-store-connect → altool upload; input to drop the increased-memory entitlement if signing refuses it.
  Info.plist has ITSAppUsesNonExemptEncryption = NO.
- Cloud GPU card: one Address (Tailscale name, full MagicDNS name or IP) + Pictures/Chat ports
  (18188/11434); chat URL built automatically. `HostResolver.smart` tries the name, then
  name.<tailnet> (tailnet learned from a full name or a reverse lookup), then a DNS query to
  100.100.100.100; the IP is stored as `resolvedIP` and used to connect (re-resolved at start/Test).
- Models page: collapsible groups (closed by default) with compact rows and info sheets; "+ Add
  model" sheet. Character menu = `CharacterPickerSheet`; picture mode/engine segmented controls live in
  the chat settings sheet (sliders button in the chat header). LoRA "!" = `LoRAInfoStore` (Civitai
  search, else file name; cached).
- Animate works for every picture: viewer bar, long-press menus, chat, and uploads (after picking:
  Edit / Extend / Animate row, `UI/UploadChoiceViews.swift`; the picture is saved to Caches first).

## Swift files over ~800 lines (split before growing)

ChatController (2183), GenerationController+PC (1680), GenerationController (1498),
Qwen35Model (1283), ComposerView (982), ThemedComponents (942), MLXEngine+SDXL (883),
PCEngineViews (835), ImageViewer (826), PromptBuilder (799).

## Design system (must always be followed)

- **Dark theme only:** `Theme.background`; dark glass surfaces (`.ultraThinMaterial` or
  `Theme.surface`), 1pt `Theme.border`, radius 16–24pt, soft shadows.
- **Accent = `Theme.accentGradient`** (cyan→purple). Never default iOS blue (`.blue`,
  `.accentColor`, system-blue checkmarks). `Theme.accent` only for small tints.
- Icons: SF Symbols white/light gray; gradient only for selected/active. Text: white primary,
  `Theme.textSecondary/Tertiary` secondary; `Theme.danger` only for destructive actions.
- **No system UI menus/dialogs:** no `.confirmationDialog`, `.actionSheet`, `.alert`, default
  `Menu`, `Picker`, segmented pickers or `Form`. Use `UI/ThemedComponents.swift`: `ThemedMenu`,
  `ThemedPopover`, `.themedConfirm`, `.themedPrompt`, `.themedNotice`, `ThemedSheet`,
  `ThemedPillButton`, `ThemedChip`, `ThemedSegmented`, `ThemedToggleRow`, `ThemedTextField`,
  `ThemedStepper`. `.contextMenu` only monochrome (`.tint(Color.primary)`, plain Buttons).
- **Menus:** `ThemedMenu` / `ThemedPopover` only: closes the keyboard first, height = content
  (scrolls when taller, selected row in view), never under bars/keyboard, rows ~44pt, radius
  18pt, width ~280pt, opens above its button with an arrow. 1–4 small choices = a row of pills.
- **Card rows:** `PeekingCardRow` (next card peeks in, fade, page dots, selection follows corners).
- **Buttons:** pill-shaped dark glass; primary = white pill with black text or gradient pill.
- **Animations:** spring scale + fade; `Haptics.light()` on important actions.

## Code rules

- Keep views small: every card, row, pill and panel its own `struct`, explicit types (typed
  closure parameters, e.g. `{ (item: GalleryItem) in … }`) — Xcode's type checker gives up
  on long bodies. No `await` inside `?:` / `||` right-hand sides.
- Swift 5 language mode; `@MainActor` stores; must compile with Xcode 26 (Swift 6.2+), not 16.4; packages in
  `project.yml` stay compatible with Xcode 26. Deployment target stays iOS 18.
- Before finishing UI work, search for `Menu {`, `Picker(`, `.confirmationDialog`, `.alert(`,
  `.actionSheet`, `.blue`, `.accentColor`.
