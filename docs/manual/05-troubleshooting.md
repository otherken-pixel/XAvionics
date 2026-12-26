# Troubleshooting

Use the decision tree in the Pilot's Guide reader, or follow the branches below. Each branch ends with a concrete check.

## X-Plane UDP / BECN not found

**Start:** Host is blank or discovery never offers a host.

1. Is X-Plane 12 running with a flight loaded?
   - No → start X-Plane and load an aircraft.
   - Yes → continue.
2. Are Settings → Network UDP port **49000** and incoming connections enabled?
   - No → enable them, then retry discovery.
   - Yes → continue.
3. Did **Use discovered X-Plane** appear?
   - Yes → tap it, confirm Connection shows LIVE.
   - No → continue.
4. Are both devices on the same subnet, with firewall UDP 49000 allowed?
   - No → fix Wi-Fi / firewall, then retry BECN (`239.255.1.1:49707`).
   - Yes → continue.
5. Enter the X-Plane IP manually (`127.0.0.1` on the same Mac, or the LAN address). Add `:49000` if needed.
6. If the iPad still cannot discover, multicast may be blocked or the multicast entitlement may be missing. Manual IP is the supported fallback.

## Local Network permission denied

**Start:** Discovery, PanelSync, or Bonjour fails immediately after launch or pairing.

1. Open iPadOS / macOS Settings → Privacy → Local Network.
2. Turn **XAVIONICS** on.
3. Force-quit and relaunch XAVIONICS.
4. Retry BECN discovery or PanelSync pairing.
5. If the prompt never appears, toggle Local Network off and on, then relaunch.
6. Guest Wi-Fi and client isolation still block local traffic even when permission is granted. Join the same primary SSID as the X-Plane computer.

## No audio, mic, or VHF radio filter

**Start:** PTT is silent, you hear no controller, or the headset filter seems wrong.

1. Is Bench Mode or AI IFR active? Offline radio needs one of those, or a live X-Plane session with ATC enabled.
2. Grant Microphone permission when asked. Voice readback also needs Speech Recognition if you opted in.
3. Confirm the device is not muted and the correct output (speaker, headset, Bluetooth) is selected.
4. Settings → **VHF AM Radio Headset Filter**:
   - On — 300–3 kHz band-limit plus light static
   - Off — full-range controller audio
5. If Hybrid TTS fails, Apple on-device speech should still talk. Check the selected Controller Voice and keys.
6. Hold PTT, speak, release or tap again to send. A stuck mic is cancelled if PTT is released during startup.
7. Mac default PTT is hold **Spacebar**. Confirm the binding in Keyboard Shortcuts.

## AI ATC API key errors

**Start:** Test Key fails, Free Flight stays on offline fallback, or consent blocks the provider.

1. Is a key saved for the **selected** provider (Gemini, Grok, OpenAI, or Claude)?
   - No → paste the key, tap Save. Keys stay in the Keychain.
   - Yes → continue.
2. Has **Third-Party AI Consent** been granted for that provider?
   - No → allow the 5.1.2(i) prompt, or the request is refused.
   - Yes → continue.
3. Tap **Test Key**. Read the status line:
   - HTTP 401 / 403 — key rejected; paste a current key
   - Missing key — Save did not stick; check Keychain / Until You Quit
   - Consent required — grant consent
   - Network error — check internet; panels still work offline
4. For ElevenLabs voice, save the ElevenLabs key and grant ElevenLabs consent separately.
5. Realtime Voice needs the selected Gemini, Grok, or OpenAI key, consent, and a working network. Failure falls back to Hybrid PTT. Claude stays on Hybrid PTT.
6. Remove Key and Save again if a truncated paste is suspected.

XAVIONICS never displays a full saved key and never includes billing links.

## StoreKit restore purchases

**Start:** A panel pack should be owned, but the panel stays locked, or Restore seems to do nothing.

1. Sign in with the Apple ID that bought the pack. Family Sharing applies to these non-consumables.
2. If Settings shows **Avionics Store**, open it. Otherwise the store UI is still in Coming Soon preview; Restore remains available when the store flag is on.
3. Tap **Restore Purchases**. StoreKit syncs with the App Store (`AppStore.sync()`).
4. Wait for the restore to finish, then reopen the screen picker.
5. If restore fails: check network, confirm the Apple ID, then try again. Demo mode can preview a locked panel without a purchase.
6. The free SR22 suite (PFD, MFD, GTN 650Xi, GFC 500, GTX 345, GI 275, PMA audio) stays unlocked with no purchase.

Paid panel views ship later. Restore still records ownership for when those views arrive.

## Still stuck

Open the Pilot's Guide, search for the symptom (`BECN`, `squawk`, `Local Network`, `ElevenLabs`), or use the cockpit **?** button on the failing screen.
