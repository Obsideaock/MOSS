# MOSS Radio (iPhone)

The iPhone side of [MOSS](../../README.md). Through a MeshCore radio on
Bluetooth (a T1000-E, a T-Beam, any radio with the **companion Bluetooth**
firmware), it:

- **reads Wikipedia and community pages** from the Seed Vault, laid out like
  the PC reader: Obsidian's dark look (or light, following the phone), a
  title with fold-out Properties (source, licence, how it arrived), a key
  facts card, tables, formulas, and a floating toolbar for contents, find in
  page and text size. Everything is encrypted end to end, like the laptop
  reader.
- **shows the text while spores arrive**, under a "Receiving over radio"
  card with the spores filling in. A lost spore holds back the rest until
  its repair lands (the page is compressed, so it can only be read in order).
  Nothing is kept until the whole page passes its checks.
- **knows which links are saved**: solid links open straight away, dotted
  ones aren't on the phone yet (tap: get it now, or Read later), orange ones
  are on your Read later list. Saved titles mentioned in an article become
  links by themselves, as on the PC.
- **searches the phone as you type**, with no radio, and asks the Seed Vault
  when you press Search. Recent searches are kept.
- keeps a **download queue**: Read later, "get all the links in this
  article", and fresh copies wait their turn and start when the radio
  connects.
- **range-tests** the link to a Seed Vault: pings every few seconds, the
  vault answers each with how well it heard you, and every ping lands on a
  map with its signal both ways and its distance. Export as CSV.
- shows everything MOSS-related the radio hears on `#moss`, with its signal.
- runs a **self-check** that replays bytes made by the Python MOSS, to prove
  the phone speaks MOSS exactly: encryption, spores, early decryption,
  community page signatures, pings.

Community pages are checked like on the PC: the author's signature, the key
owning the address, the exact signed record, and the body's hash. A page
older than one you've already seen is refused.

Not in this version yet: writing and uploading pages, vault specs and spore
prints. The laptop reader does those.

## Build and install (xtool)

Unzip this folder into `~/ios-development/projects/` (so it's
`~/ios-development/projects/MossRadio`), plug the iPhone into the PC (or have
it on the same Wi-Fi), unlock it, and run:

```bash
cd ~/ios-development/projects/MossRadio
./run-on-iphone.sh
```

That builds the app, registers it with the renewal kit, and installs it.
`./run-on-iphone.sh --no-install` builds and registers only.

The first build takes a while (the SDK's modules compile once). If it stops
with compiler errors, send them over: this was written without a Mac, so the
first build is the real compile test.

- Bundle ID: `com.openlonehollow.MossRadio`. Don't change it: a new ID is a
  new app to iOS, and uses another of the free account's three app slots.
- No extensions, no paid-account capabilities. Bluetooth and location
  (with their background modes) are all it asks for.
- Everything it keeps (the trusted vault, range tests, saved articles,
  settings) is saved as it changes, so a renewal reinstalling it loses nothing.

## First run

The app opens on the Read tab. To connect:

1. **Radio tab → Find radios**, and tap your radio. Disconnect the MeshCore
   phone app from it first: a radio takes one Bluetooth connection at a time.
   The first time, iOS asks for the radio's **PIN** (in the MeshCore app, or on
   the radio's screen). The app then finds or creates `#moss` on the radio.
2. **Vault tab → Look for the Seed Vault.** The first vault heard is trusted;
   check its fingerprint matches the Pi's (`moss vault-info`).
3. **Vault tab → Run the self-check.** All 15 checks should pass.

## Range testing

1. Stand by the Seed Vault and tap **I'm at the Seed Vault: set its spot
   here** (Range tab), so pings get a distance.
2. **Start a range test**, put the phone in your pocket and walk or drive.
   It keeps going with the screen off.
3. Each dot on the map is a ping: **green** answered, **red** no answer,
   **grey** never sent. Tap **Earlier tests** to see a finished test and
   **Export as CSV**.

**Direct only (no repeaters)**, on by default, sends pings that only radios in
direct range hear, so the test measures the link itself and doesn't load
the shared mesh. Turn it off to test reaching the vault through repeaters.

The Seed Vault needs MOSS 0.6.1 or newer to answer pings (`moss update` on
the Pi). It answers at most one ping every 3 seconds, whoever sends them, and
`--no-pings` turns answers off.

## Reading

- **Read tab**: the library (Wikipedia, Read later, Up next, Community) with
  search on top. Swipe a saved article to delete it; long-press for a fresh
  copy. The pill top right shows the radio; tap it for the Radio tab.
- **In an article**: tap a dotted link for get it now / Read later. The
  toolbar has contents (with every link in the article, and a button to get
  the missing ones), find in page, text size and typeface, a fresh copy, and
  share / copy / delete.

## How it fits together

| File | What it does |
|---|---|
| `RadioLink.swift` | Bluetooth link to the radio, the `#moss` channel, fetching queued messages |
| `MeshCore.swift` | The MeshCore companion protocol: commands and replies |
| `MossProtocol.swift` | MOSS datagrams: spores, repairs, pings, search results |
| `Seal.swift` | Encryption: sealed requests, capsules, the trusted vault (CryptoKit) |
| `MossClient.swift` | One request start to finish: retries, repairs, checks, the live preview |
| `LiveText.swift` | Reading spores early: the ChaCha20 keystream and partial unzipping |
| `CommunityPage.swift` | Community pages: checking signatures and records, keeping them |
| `Shelf.swift` | The download queue, Read later, recent searches, searching the phone |
| `Library.swift` | Saved articles |
| `ArticleText.swift` | Reading MOSS articles: blocks, links, key facts, tables, formulas |
| `ArticleRender.swift` | Styling them: link states, find in page, the text views |
| `ArticleView.swift`, `ReadView.swift` | The article screen and the Read tab |
| `Theme.swift` | Colours (Obsidian's greys, moss green) and shared pieces |
| `RangeTester.swift`, `Location.swift`, `MapView.swift` | Range tests, GPS and the map |
| `SelfCheck.swift`, `TestVectors.swift` | The self-check; vectors made by `tools/make_ios_vectors.py` |
| `RadioView.swift`, `RangeView.swift`, `VaultView.swift`, `App.swift` | The other tabs |

Licence: GPL-3.0-or-later, like the rest of MOSS.
