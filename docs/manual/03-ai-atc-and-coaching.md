# AI ATC and Coaching

AI ATC is optional. Every avionics panel and the offline ATC trainer work with no API key. This chapter covers Bring Your Own Key (BYOK) providers, Hybrid PTT versus Realtime Voice, controller speech, iCloud Keychain storage, the App Store Guideline 5.1.2(i) disclosure, Free Flight, Scenarios, and Readback Coaching.

XAVIONICS does not sell API credits and does not include purchase links. You paste a key you already have from the provider.

## BYOK providers

Settings → **AI ATC (Optional · Bring Your Own Key)** lets you pick one controller provider:

- **Gemini**
- **Grok**
- **OpenAI**
- **Claude**

Each provider has its own Keychain slot. Save, Test Key, and Remove Key act on the selected provider. Switching providers does not delete the other saved keys.

If no key is set, Free Flight falls back to the offline IFR controller.

## Hybrid PTT vs Realtime Voice

**Hybrid PTT** is the default path for every provider:

1. Hold or tap **PTT** and speak, or type a radio call.
2. On-device or provider transcription produces a pilot transcript.
3. The selected provider returns a structured controller reply.
4. The reply is validated, then spoken with the selected controller voice.

Gemini also offers **Voice Mode**:

- **Precision IFR** — Hybrid PTT (transcribe + structured reply + TTS)
- **Live 1 (Experimental)** — Realtime Voice with Gemini Live audio

Realtime Voice streams microphone audio only while PTT is held. If a live session fails, XAVIONICS falls back to Hybrid PTT. Grok, OpenAI, and Claude currently use Hybrid PTT. Claude has no provider realtime audio path.

## Controller voice (TTS)

When the controller reply is text, pick **Controller Voice**:

- **Apple On-Device (Free)** — default, no extra key
- **Gemini TTS** — uses the Gemini key
- **OpenAI TTS** — uses the OpenAI key
- **Grok TTS** — uses the Grok key
- **ElevenLabs (BYOK)** — uses a separate ElevenLabs key

ElevenLabs quality options:

- **Flash / Turbo (low latency)**
- **Quality (Multilingual v2)**

If a paid TTS engine fails or has no key, speech falls back to Apple on-device voice. Optional **VHF AM Radio Headset Filter** band-limits controller audio to a 300–3 kHz headset sound with light static.

## iCloud Keychain storage

API keys are stored in the Keychain, never in UserDefaults. With the same Apple ID, iCloud Keychain syncs keys across Mac, iPad, and Duo.

If the Keychain is unavailable, a key may last only until you quit (**Until You Quit**).

PanelSync can send the active provider key, and the ElevenLabs key, to already paired devices over the encrypted pairing session. That share is explicit: **Send Key to Connected PanelSync Devices**.

## App Store Guideline 5.1.2(i)

Before XAVIONICS sends data to a third-party AI provider, it asks for consent. The disclosure names the provider and what is sent:

- Pilot speech or transcript
- Current flight snapshot
- Aircraft callsign

ElevenLabs consent is separate and covers controller text sent for speech synthesis.

You can revoke consent later in Settings under **Third-Party AI Consent**. After revoke, that provider is not contacted until you allow it again.

AI ATC remains optional. Panels and the offline trainer do not require consent or a key.

## Free Flight

**ATC Mode → AI IFR** (Free Flight) files or continues an IFR or VFR flight with a live or Bench Mode aircraft:

- Set tail number and ATC aircraft type
- Open the ATC drawer or the ATC Coach screen
- Use yoke **PTT**, the floating PTT button, or hold Spacebar
- Optional party-line chatter, proactive handoffs, and deviation callouts

The floating PTT button is on by default on iPad and Duo, and off by default on Mac.

## Scenarios

**ATC Mode → Scenarios** and the scenario picker load scripted IFR/VFR flights for Bench Mode. Scenarios include clearances, handoffs, approaches, and radio drills. The offline trainer restores the live X-Plane plan when Bench Mode ends.

## Readback Coaching

The ATC Coach grades readbacks:

- Copy-by-ear masking for scratchpad practice
- Optional on-device voice mic readback check
- Controller speech pace
- Radio coach modes for training versus live-style calls

Microphone and speech recognition are used only when you opt into voice readback or PTT. They are not used for panel flying.

## Test a key

**Test Key** checks the selected provider and reports success or a short error. Typical failures: missing key, consent not granted, HTTP 401/403, or no network. See Troubleshooting for the key-error tree.
