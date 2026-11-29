# Read-aloud TTS engine: research (2026-11-29)

**Goal:** pick a text-to-speech engine for the "read my selection" command: highlighted text, cleaned up by an LLM, then read aloud. It needs high quality and a low price. English is required; Mandarin and mixed English/Chinese are a strong plus.

## Recommendation

| Role | Engine | Why |
|---|---|---|
| **Default** | **Speechify Simba 3.5** via OpenRouter (`speechify/simba-3.5`) | Arena Elo 1298 (#5 of 106), 91 ms to first audio, $11.25 per 1M chars (~$0.53/h). Lists Chinese and handles mixed-language input. Uses the OpenRouter key, billing and logging the app already has. |
| **A/B contender** (same endpoint, change the model id) | Gemini 3.8 Flash-Lite TTS (`google/gemini-3.8-flash-lite-tts`) | Elo 1266 (#11). Chinese (Simplified and Traditional) and Cantonese are listed, and `instructions` steers the delivery. $11/1M today, but it doubles to ~$22 on 2027-01-01, and first audio is slower (339 ms). |
| **Cheaper / offline** | **Qwen3-TTS-12Hz 0.6B or 1.7B** on MLX (`MLXAudioTTS`, already in the pinned `mlx-audio-swift` checkout) | $0. Apache-2.0. Chinese and English, including Beijing and Sichuan voices. Chunk streaming. No new package: add the `MLXAudioTTS` library product, which the pinned manifest already exports. Not on the Artificial Analysis arena (TTS Arena V2 did not load); speed on this Mac not measured. |
| Offline, to evaluate next | Ming-3.0-tts-0.5B (MIT) | Best open model that also allows commercial use (Elo 1179). Seven languages including zh and en. Needs an `mlx-audio-swift` pin bump, which also touches the Qwen3-ASR code. |
| **Fallback** (always works) | Apple `AVSpeechSynthesizer` | Free, instant, offline. zh_CN/zh_TW/zh_HK voices are installed on this Mac. Not on any arena; quality below the cloud engines (**unverified**, not listened to). Covers OpenRouter outages and no network. |

**Before shipping:** run a 3-clip listening A/B (English article, Chinese email, mixed English/Chinese) of Simba 3.5 against Gemini 3.8 Flash-Lite. The arena page never mentions Chinese, so treat its Elo as English quality: Mandarin quality is unverified for every engine.

## OpenRouter has TTS now

- **Endpoint:** `POST https://openrouter.ai/api/v1/audio/speech`. It is OpenAI-compatible. Audio APIs were announced on 2026-05-01 ([blog](https://openrouter.ai/blog/announcements/announcing-audio-apis)). Spec: [create-speech](https://openrouter.ai/docs/api/api-reference/tts/create-speech.md).
- **Body:** `model`, `input` (a string, or turns for multi-speaker), `voice` (required by most providers), `response_format` (`mp3` | `pcm` | `wav`, default `pcm` = 16-bit LE), `speed` (only some models honour it), `instructions` (OpenAI, Gemini and Fish only), `input_references` (voice cloning), `provider` (`order`/`only`/`zdr`/...), `output_delivery` (`stream` default | `url`).
- **Streaming:** the default is "raw audio bytes" in the response body, with no `stream` flag. Whether bytes arrive incrementally for every provider (as opposed to after the whole clip is made) is **not verified**.
- **Cost:** no usage or cost field is documented in the TTS response; **not verified** whether `/generation` reports it.
- **Model list:** `GET /api/v1/audio/speech/models` (39 models, with voices and parameters) and `GET /api/v1/models?output_modalities=speech` (43, with prices). Both fetched 2026-11-29.
- **Chat route:** chat models can also return audio via `/chat/completions` with `modalities:["text","audio"]` and `stream:true` (pcm16 only) ([docs](https://openrouter.ai/docs/features/multimodal/audio)). That route is not needed here.
- **OpenAI is missing:** `gpt-4o-mini-tts` was named in the May launch post but is **not in either list today** (the `/api` page of the dated snapshot `gpt-4o-mini-tts-2025-12-15` returns 404).

### OpenRouter TTS prices (from `/api/v1/models`, 2026-11-29)

Unit: per character for providers that bill by character (it matches the vendors' own prices, e.g. ElevenLabs $0.00004 = $40/1M). Gemini bills per token: input text plus output audio.

| Model id | $ / 1M chars | Note |
|---|---|---|
| `hexgrad/kokoro-82m` | 0.99 | Together and DeepInfra |
| `heygen/heygen-voice-1-turbo` | 4 (a `:free` variant exists) | not on the arena |
| `fish-audio/drama-3` | 10 | probably a promo: direct price goes to $50/1M bytes after Nov 30 |
| `speechify/simba-3.5` | **11.25** (re-read from the API) | Speechify's own list price is $15 on the low plans |
| `google/gemini-3.8-flash-lite-tts` | $0.50 in / $6 out per 1M tokens (≈$11/1M chars) | Google doubles this on 2027-01-01 |
| `google/gemini-3.8-flash-tts` | $0.50 / $9 per 1M tokens (≈$16.5/1M chars) | doubles on 2027-01-01 |
| `mistralai/voxtral-mini-tts-3-0` | 13 | |
| `fish-audio/s2.1-pro` | 15 (a `fish-audio/s2.1-pro-free:free` variant exists) | |
| `x-ai/grok-voice-tts-1.0`, `qwen/qwen-audio-3.0-tts-flash`, `microsoft/mai-voice-2.1-flash`, `assemblyai/assemblyai-tts-1` | 15 | |
| `qwen/qwen-audio-3.0-tts-plus`, `qwen/qwen3-tts-1.7b`, `bytedance-seed/seed-tts-3-0` | 20 | Seed-TTS 3.0 has 502 voices, many Chinese. Not on the arena. |
| `microsoft/mai-voice-2.1` | 22 | |
| `deepgram/aura-2` | 30 | no Chinese |
| `elevenlabs/eleven-v4-turbo`, `eleven-flash-v2.5` | 40 | |
| `minimax/speech-2.8-turbo` / `-hd` | 60 / 100 | |
| `elevenlabs/eleven-v4`, `eleven-v3` | 80 | |

## Conversions used

- **Per hour:** 780 chars per minute = **46,800 chars per hour**, so 1M chars ≈ 21 h. Source: Cartesia, "roughly 750 to 800 credits per minute", 1 credit = 1 char ([pricing](https://cartesia.ai/pricing)). $/h = $/1M × 0.0468.
- **Token-billed engines (Gemini, OpenAI):** the $/1M chars figures are Artificial Analysis's conversions, labelled "AA".
- **Chinese text:** Mandarin is spoken at roughly 4–5 chars/s (**unverified** estimate), so a per-character price likely buys ~3× more audio for Chinese than for English. **Fish bills per UTF-8 byte**, and a Chinese character is 3 bytes, which cancels that advantage ([Fish pricing](https://docs.fish.audio/developer-guide/models-pricing/pricing-and-rate-limits)).

## Quality source and caveats

- **Source:** Artificial Analysis Speech Arena, which covers 106 models and 20 open-weight ones ([leaderboard](https://artificialanalysis.ai/text-to-speech/leaderboard)). Elo and median time to first audio (TTFA) were read from the JSON embedded in [artificialanalysis.ai/text-to-speech](https://artificialanalysis.ai/text-to-speech) on 2026-11-29.
- **TTFA is measured from AA's servers straight to each vendor.** OpenRouter adds a hop (not measured).
- **The arena page never mentions Chinese or Mandarin.** Treat Elo as English quality only. Mandarin and mixed-language quality is **unverified** for all engines.
- **TTS Arena V2 (Hugging Face)** rendered no rows (Space and ttsarena.org): **not used**.

## 1. Cloud APIs

| Engine | $/1M chars (lasting price) | $/h | Elo (rank) | TTFA ms | Streaming | Voices | Chinese | On OpenRouter |
|---|---|---|---|---|---|---|---|---|
| Qwen-Audio-3.1-TTS-Plus (Alibaba) | 30 intl / 20 Beijing ([page](https://www.alibabacloud.com/help/en/model-studio/qwen-audio-3-1-tts-plus)) | 1.40 | 1301 default voice; 1349 "provider voice" (#1) | not measured | WebSocket + HTTP | voice list (count not stated) | yes, 20 dialect regions, 16 languages ([summary](https://ai-tldr.dev/models/qwen-audio-3-1-tts/index.md)) | no (3.0 Plus is: $20, Elo 1262) |
| Qwen-Audio-3.1-TTS-Flash | $0.23 in / $1.87 out per 1M tokens ([page](https://www.alibabacloud.com/help/en/model-studio/qwen-audio-3-1-tts-flash)) | ? (audio tokens/s not stated; **unverified**, could be very cheap) | not ranked | – | WebSocket | voice list | yes | no |
| Eleven v4 Turbo | 40 ([pricing](https://elevenlabs.io/pricing/api)) | 1.87 | 1345 (#2) | 206 | yes (WebSocket) | 21 on OpenRouter; library direct | Mandarin + Cantonese ([models](https://elevenlabs.io/docs/overview/models)) | yes |
| Eleven v4 | 80 | 3.74 | 1340 (#3) | 581 | yes | 21 / library | yes | yes |
| StepAudio 3 TTS (StepFun) | ~14 (AA; vendor ¥2.5/10k chars **unverified**) | 0.66 | 1310 (#4) | **4597** (too slow) | ? | ? + cloning | likely (**unverified**) | no |
| **Speechify Simba 3.5** | 15 Free/Starter, 12 Pro, 10 Scale ([changelog](https://docs.speechify.ai/tts/changelog)); **11.25 on OpenRouter**. AA's $6.58 is the launch rate, which ended Nov 21. | 0.53 | 1298 (#5) | **91** | yes | 20 on OpenRouter | `zh` + mixed-language auto-detect ([languages](https://docs.speechify.ai/build/guides/text-to-speech/language-support)) | yes |
| Cartesia Sonic 3.6 | 39 (Startup plan) to 65 (overage) ([pricing](https://cartesia.ai/pricing)); AA 49 | ~2.3 | 1297 (#6) | 295 | WebSocket (**unverified** on page) | library + cloning | `zh` ([docs](https://docs.cartesia.ai/build-with-cartesia/tts-models/latest)) | no |
| Gemini 3.8 Flash TTS | AA 16.49 now, **~33 from 2027-01-01** ([pricing](https://aistudio.google.com/docs/pricing)) | 0.77 → 1.54 | 1286 (#7) | 681 | yes, PCM 24 kHz | 30 + extended library | Hans/Hant + Cantonese, 130+ languages, auto-detected ([docs](https://aistudio.google.com/docs/speech-generation)) | yes |
| Fish Audio Drama 3 | 50 per 1M **bytes** (promo $10 ends Nov 30) | 2.3+ | 1280 (#8) | 256 | WebSocket | library / cloning | Fish S2 has zh in Tier 1; Drama 3 zh **unverified** | yes ($10 now) |
| Inworld Realtime TTS-2 | 25 on-demand / 20 Creator ([pricing](https://inworld.ai/pricing)) | 1.17 | 1273 (#10) | 181 | yes | ? | **unverified** (docs need a login) | no |
| Smallest.ai Lightning V3.1 Pro (2026 newcomer) | 19.50 (AA) | 0.91 | 1279 (#9) | 204 | ? | ? | **unverified** | no |
| **Gemini 3.8 Flash-Lite TTS** | AA 11.03 now, **~22 from 2027-01-01** | 0.52 → 1.03 | 1266 (#11) | 339 | yes | 30 + extended library | as Flash (100+ languages) | yes |
| Inworld TTS-2 Flash | 15 / 10 | 0.70 | 1216 (#19) | 79 | yes | ? | unverified | no |
| Mistral Voxtral 3 TTS | 13 | 0.61 | 1211 (#20) | 468 | ? | 66 on OpenRouter | **unverified** | yes |
| Fish S2.1 Pro | 15 per 1M bytes | 0.70 | 1179 (#26) | 231 | WebSocket | library / cloning | zh Tier 1 (S2) | yes, plus a free variant |
| MiniMax Speech 2.8 HD / Turbo | 100 / 60 (AA, OpenRouter) | 4.68 / 2.81 | 1173 / 1151 | 471 / 441 | ? | ? | strong per vendor (**unverified**) | yes |
| Azure HD 2.5 / Azure Neural | 22 / 15 (AA; Azure's page shows blanks) | 1.03 / 0.70 | 1153 / 1034 | 174 / 169 | yes | MAI-Voice-2.1: 97 on OpenRouter | large zh catalogue (**unverified**) | MAI-Voice-2.1 only ($22 / $15) |
| OpenAI gpt-4o-mini-tts | $0.60 in / $12 out per 1M tokens ([pricing](https://developers.openai.com/api/docs/pricing)); ≈$0.015/min ≈ $19/1M chars (**unverified** estimate) | ~0.90 | **not on the arena** | – | chunked; pcm/opus | 13 | "follows Whisper"; voices English-optimised ([guide](https://developers.openai.com/api/docs/guides/text-to-speech)) | **no** (removed) |
| OpenAI tts-1 / tts-1-hd | 15 / 30 | | 1087 / 1109 | 1426 / 2399 | | 9 | | shuts down 2027-01-06 |
| Google Chirp 3: HD | 30, first 1M/month free ([pricing](https://cloud.google.com/text-to-speech/pricing)) | 1.40 | 1062 (#67) | 1448 | gRPC streaming (**unverified**) | ? | yes (**unverified** list) | no |
| Hume Octave 2 | 87.50 (AA) | 4.10 | 1061 | not measured | ? | ? + voice design | ? | no |
| Deepgram Aura-2 | 30 | 1.40 | not ranked (Flux TTS: 1052) | 285 (Flux) | WebSocket | 90 | **no**: 7 languages ([docs](https://developers.deepgram.com/docs/tts-models)) | yes |
| Kokoro-82M hosted | 0.62–0.99 | 0.03–0.05 | 1061 | 976–1870 | | 54 | v1.1-zh (quality **unverified**) | yes ($0.99) |

**Swift path, every OpenRouter engine:**

1. `URLSession` POST to `/api/v1/audio/speech` with `response_format:"pcm"`, building the request with `OpenRouter.post` (it returns a `URLRequest`; `OpenRouter.send` buffers the whole body, so streaming needs a new call beside it).
2. Read `session.bytes(for:)` into an `AVAudioEngine` + `AVAudioPlayerNode`.
3. Assume 24 kHz mono s16le. True for Gemini and OpenAI; **unverified** for Speechify, so read it per model.

Speak the text sentence by sentence (one request each) so a long selection starts playing fast, and log through `CloudLog` like the other cloud calls. **Direct Alibaba, Cartesia or Inworld** each need a new API key and a secrets entry.

## 2. On-device (Apple Silicon, Swift)

**Speed and memory on this Mac are not measured for any model below** (first follow-up). Elo is from Artificial Analysis where the model is ranked.

| Model | Licence | Size | Elo | Chinese | Voices | Streaming in Swift | Swift path | Maturity |
|---|---|---|---|---|---|---|---|---|
| **Qwen3-TTS-12Hz** (0.6B / 1.7B; Base, CustomVoice, VoiceDesign) | Apache-2.0 ([card](https://huggingface.co/Qwen/Qwen3-TTS-12Hz-1.7B-CustomVoice)) | 0.6B (8-bit) / ~2B | **not ranked**. AA's "Qwen3 TTS" at 932 is the hosted `qwen3-tts-vc-realtime` (`isOpenWeights:false`), not this model. Vendor Seed-TTS WER zh 0.77 / en 1.24 (1.7B Base). | yes, 10 languages; Beijing (Dylan) and Sichuan (Eric) voices | 9 presets: Vivian, Serena, Uncle_Fu, Dylan, Eric (zh); Ryan, Aiden (en); Ono_Anna; Sohee. Plus voice design and cloning. | **yes**: `generateStream(..., streamingInterval: 0.32)` yields audio chunks | `MLXAudioTTS` in **pinned `244458d`**: add the product to `Package.swift` | mlx-audio-swift: MIT, 823★, v0.2.1 (2026-11-19) |
| **Ming-3.0-tts-0.5B** (Ant Group) | **MIT** ([card](https://huggingface.co/inclusionAI/Ming-3.0-tts-0.5B)) | 0.5B (Qwen2.5 backbone), 44.1 kHz | **1179** (#27; best open model with commercial use allowed) | zh, en, de, es, fr, ko, ja + Sichuanese/Cantonese. Seed-TTS WER zh 0.80 / en 1.58 | built-in (UK_George, US_Emma, 灵小柔, 灵楷 ...) | per text fragment ([README](https://github.com/Blaizzy/mlx-audio-swift/blob/main/Sources/MLXAudioTTS/Models/Ming/README.md)) | `mlx-audio-swift` **main only**: needs a pin bump | new (Oct 2026) |
| Breeze TTS 2 | **research / non-commercial** weights ([card](https://huggingface.co/BreezeBlue/Breeze-TTS-2)) | 3B | **1231** (#15, best open overall) | en + zh | voice design or cloning only, no presets | no: yields the whole waveform | pinned rev | licence rules it out for a Sparkle-shipped app |
| Fish S2 Pro | Fish Research Licence (non-commercial) | ~5B | 1105 | zh Tier 1 | cloning | ? | pinned rev (8-bit) | heavy |
| Fish Audio Drama 3 | Fish Community Licence | 35B MoE (3B active); 48 GB GPU advised | 1280 | ? | | | no Swift port | not practical in a menu-bar app |
| Kokoro-82M | Apache-2.0 ([card](https://huggingface.co/hexgrad/Kokoro-82M)) | 82M | 1061 | via separate `Kokoro-82M-v1.1-zh` weights (FluidAudio `.mandarin` variant); quality and mixed-language handling **unverified** | 54 (v1.0) | no (synthesises in parallel; 3 s of audio in 36–54 ms on an M5 Pro per FluidAudio) | **not in mlx-audio-swift**. Options: [FluidAudio](https://github.com/FluidInference/FluidAudio) `KokoroAneManager(variant: .mandarin, version: .v3)` (Core ML, macOS 15+, Apache, 3.3k★, v0.18.5 2026-11-29), [kokoro-ios](https://github.com/mlalma/kokoro-ios) (MLX, 296★, last push 2026-01) | new dependency |
| Phonon 31M (Gradium) | Apache-2.0 | 31M | 1108 | **no** (English) | 103 | yes | FluidAudio | normalises URLs and emails itself |
| Pocket TTS (Kyutai) | open (**unverified**) | small | – | no (en + EU language packs, per FluidAudio) | 8 | yes | pinned rev; FluidAudio | |
| Kitten TTS 2 (mini 82M / 1.7B) | code Apache; weights Stellon Labs Community Licence | 7M–1.7B | – | yes (16 languages, mini) | 115 | – | **no Swift SDK** (Python/MLX, ONNX) ([repo](https://github.com/KittenML/KittenTTS)) | |
| Chatterbox | open, commercial allowed (AA); MIT **unverified** | 0.5B (**unverified**) | 1023 | Multilingual variant: 18 languages (FluidAudio) | cloning | – | mlx-audio-swift main; FluidAudio beta | |
| Orpheus 3B | open (licence **unverified**) | 3B | – | no (**unverified**) | 8 | – | pinned rev | |
| Sesame CSM-1B / Marvis | Apache (**unverified**) | 1B / 250M | – | no (**unverified**) | – | – | pinned rev (Marvis) | |
| Dia 1.6B | Apache (**unverified**) | 1.6B | – | no, English dialogue (**unverified**) | – | – | pinned rev | |
| Spark-TTS 0.5B | **unverified** (believed non-commercial) | 0.5B | – | zh + en | – | – | pinned rev | |
| IndexTTS / 1.5 | custom (**unverified**) | – | – | zh + en | cloning | – | pinned rev | |
| VoxCPM2, OmniVoice, MOSS-TTS | various | – | – | zh + en (**unverified**) | – | – | pinned rev | |
| CosyVoice, F5-TTS | Apache / F5 weights CC-BY-NC (**unverified**) | – | – | zh strong | – | – | **no Swift port found** | |
| **Apple AVSpeechSynthesizer** | system | 0 | not ranked (legacy-voice class) | zh_CN Tingting, zh_TW Meijia, zh_HK Sinji installed (`say -v '?'`) | Premium/Enhanced voices the user downloads; Personal Voice | yes (instant) | `AVSpeechSynthesizer`. Personal Voice needs `requestPersonalVoiceAuthorization` + TCC `kTCCServiceVoiceBanking`, sometimes an app restart ([forum](https://developer.apple.com/forums/thread/764814)). One voice per utterance, so mixed en/zh text must be split by language (**unverified**). | stable |

## Open questions / follow-ups

1. **Benchmark on this Mac:** time to first audio and real-time factor for Qwen3-TTS 0.6B-8bit and 1.7B, and Ming-3.0-0.5B (after a pin bump on a branch), on a 500-char English and a Chinese paragraph. Also measure RAM while the Qwen3-ASR model is loaded.
2. **Listening A/B:** Simba 3.5 vs Gemini 3.8 Flash-Lite (and Qwen-Audio-3.0-Plus on OpenRouter) on English, Chinese and mixed clips. Total cost is under $0.05.
3. **OpenRouter streaming:** check that `/audio/speech` sends bytes before the clip finishes, per provider, and how to read the cost of a TTS call.
4. **Gemini after 2027-01-01:** confirm OpenRouter's Gemini 3.8 price follows Google's doubling.
5. **Qwen-Audio-3.1-TTS-Flash:** audio tokens per second, to turn its token price into $/1M chars. It may be the cheapest high-quality Chinese option, but it needs an Alibaba Cloud key.
