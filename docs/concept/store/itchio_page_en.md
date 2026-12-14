# itch.io ストアページ掲載文(英語)ドラフト

> 執筆: Claude Code(KAN-56 / 6.7、2026-10-27)。[itchio_page_ja.md](itchio_page_ja.md)(KAN-55 / 6.6 修正後)と
> 同じ構成の英語版。日英併記でページに入れるのは KAN-65 / 7.4。
> 用語はゲーム内の英訳([locale/en.po](../../../locale/en.po))に揃えた:
> にげる人 = Runner、おに = Chaser、カモン = Taunt(掛け声は "Come on!")、きせかえ = Wardrobe、
> ジェム = Gems、ソロ練習 = Solo Practice、手がかりなし = No clues、ダイブ = Dive。
> ギミック名はゲーム内に英語表記が無いので、ここで付けた(Manhole Warp ほか)。
> 日本語版との違い: 他社タイトル名は KAN-48 / 5.5 の判断で日本語版からも外した(KAN-49)。
> 英語版は最初から他社 IP に触れない表現にしてある。日本語版の `NO INTEL` は、ゲーム内の今の表記
> (「手がかりなし」/ "No clues")に合わせた。

---

## 1. Tagline

**If they see you, you're caught. If they don't, you win. Online asymmetric tag: 1 Runner vs 3 Chasers.**

## 2. About

A third-person 3D online game of tag on a bright, colorful, toy-like map.
One **Runner** is chased by three **Chasers** (any empty Chaser slots are filled by CPU Chasers).
The Chasers don't know where the Runner is - **only at the moment they see them**,
and once they lose sight, the trail goes cold fast.
As the Runner, use the map's heights and gimmicks to stay out of sight and survive for 3 minutes.

## 3. How to Play

- At the start of each round, **one Runner** is chosen at random. Everyone else becomes a **Chaser**,
  and CPU Chasers fill any gap up to three (a round is normally 4 players).
- The round opens with an 8-second head start: the Chasers can't move, only the Runner can.
- **The Runner wins** by not getting caught for 3 minutes after the head start.
- **The Chasers win** by actually touching the Runner (real contact, not a distance check).
- While no one sees the Runner, the Chasers know nothing about their position. When one Chaser spots them,
  every Chaser learns only the **zone** the Runner is in - not the exact spot.
  Lose sight, and the clue fades after 16 seconds, back to "No clues".
- You can play alone, too. Start a room by yourself and you're the Runner against three CPU Chasers.

## 4. Controls

`WASD` Move   `Shift` Dash   `Space` Dive (leap forward)   `E` Item
`F` Taunt (`1`/`2`/`3` to pick a style)   `R` Switch Role   `Tab` Pick Runner (host only)
`Enter` Start (host only)   `Esc` Menu

## 5. Features

- **Asymmetric information**: Chasers only see a zone name and how long ago it was spotted. The Runner sees
  the direction and distance to the nearest Chaser, plus a danger warning at the screen edge.
  Each side plays with completely different information.
- **6 kinds of gimmicks**: Manhole Warps, Jump Pads, Dash Panels, Moving Platforms, Rotating Platforms and
  ? Blocks. Just touch them to use them - for escaping or for chasing.
- **A big terraced map**: 160 x 160 m, split into 9 zones. The high ground is reached only by Jump Pads and
  Manholes (up) and slides (down), so the chase plays out in three dimensions.
- **Taunts (emotes)**: the only way Chasers can talk to each other. Pick from 3 styles.
- **Wardrobe**: choose your character's outfit and hat.
- **Rating (Elo)**: your rating moves with your online results (Solo Practice is unrated).
- **Friends**: send and accept requests with Friend Codes, and see who's online.

## 6. System Requirements

Windows 10 / 11 (64-bit). **A keyboard and mouse are required**; gamepads are not supported.
Online play needs an internet connection.

> TODO(KAN-58 / 6.9): 日本語版と同じく、CPU・GPU・メモリ・ストレージの実測値を KAN-68 / 8.3 の
> クリーンな PC で測ってから書く。執筆メモ(SmartScreen の文面の前提・ポート 7844 の根拠)は日本語版の同じ節を参照。

### Installation

Extract the downloaded zip **as a whole folder** and run `ReverseTag.exe` inside it.
If you move `ReverseTag.exe` somewhere on its own, online play and hosting will stop working
(it uses the DLLs and `cloudflared.exe` in the same folder). If you play through the itch.io app, just launch it.

### Warning on First Launch (Windows SmartScreen)

The first time you run the game, Windows may show "Windows protected your PC".
This appears for apps that haven't been downloaded many times yet.
Click "**More info**", then "**Run anyway**" to start the game.

### Hosting a Room

- Nothing extra to install. The connection that lets friends join over the internet
  (a free, temporary Cloudflare tunnel address) is set up automatically by the bundled `cloudflared.exe`.
  No router port forwarding is needed.
- Windows Firewall may ask for permission the first time you host. If you only play with friends over
  the internet, you can click "Cancel" (allow it if players on your home network will join).
- You may not be able to host (you can still join) in these cases. The lobby shows the reason and what to do.
  - Your antivirus quarantined or deleted `cloudflared.exe` (restore it, or extract the whole folder again)
  - Running PowerShell is blocked on the PC (e.g. a work or school PC)
  - Your network blocks outgoing connections to Cloudflare (port 7844)

### Network Requirements

- Joining, rankings and friends: outgoing HTTPS / WebSocket (port 443)
- Hosting: the above, plus outgoing connections to Cloudflare (port 7844)

## 7. Notes and Known Limitations

- Windows only for now (no builds for other platforms are included).
- The Windows version is played with keyboard and mouse. (The on-screen touch buttons are for the browser
  version on touch-screen devices, not for the Windows version.)
  > TODO(KAN-61 / 6.12): 日本語版と同じく、ブラウザ版を itch.io に載せることになったら、スマホのタッチ操作と
  > その制約(横向き固定・ホストはできない等)をここに足す。
- Online play connects you to other players. The temporary address a host creates changes every time.
- If your game is out of date, you may not be able to connect because the network versions don't match
  (an error message will tell you). If only one of you has updated, please update to the latest version.
- Photosensitivity warning: Some scenes have flashing lights and colors. If you have ever had a seizure
  triggered by flashing lights, talk to a doctor before playing. If you feel unwell while playing, stop right away.

## 8. Purchases

> 執筆メモ(KAN-115。ページには載せない): ジェムを売らない版の文面。売る版に戻すときの注意は日本語版の同じ節を参照。

In-game "Gems" are not sold in this version, and there are no real-money purchases inside the game.
For the terms of use, see (currently in Japanese):

- [End User License Agreement (EULA)](https://oekklab-source.github.io/Tag_game/legal/terms.html)
- [Privacy Policy](https://oekklab-source.github.io/Tag_game/legal/privacy.html)
- [Legal notice under the Japanese Act on Specified Commercial Transactions](https://oekklab-source.github.io/Tag_game/legal/tokushoho.html)

## 9. Credits

> 生成 AI の一文は日本語版と同じ範囲(KAN-47。2026-10-25 に Yes・4区分すべてと決定)。
> 根拠は [docs/AI_GENERATED_ASSETS.md](../../AI_GENERATED_ASSETS.md)。

- Made with Godot Engine
- Licenses for the third-party software and fonts we use (cloudflared, Epic Online Services,
  M PLUS Rounded 1c and more) are in the in-game "Credits & Licenses" screen (bottom left of the title screen)
  and in `THIRD_PARTY_LICENSES.txt` / `GODOT_LICENSES.txt` in the downloaded folder.
- Generative AI was used to make this game: the title music, the concept art for the characters
  and costumes (used as references for the 3D models), most of the program code, and the in-game text
  and this page's text.
- This game uses Epic Online Services (EOS) provided by Epic Games, Inc. for matchmaking, rankings,
  friends and other online features. Epic Games, Inc. expressly disclaims all representations, warranties,
  conditions and liabilities, express or implied, in connection with Epic Online Services.

## 10. Contact & Bug Reports

> 日本語版と同じ窓口・同じ手順(KAN-71)。

For bug reports and questions, please email oekklab@gmail.com.
It helps us find the cause if you include:

- **The game version**: shown like "Ver 1.0.0 (Protocol v14)" at the bottom right of the title screen
  and in the "Contact & Bug Reports" section of the Settings screen
- **The log file**: `godot.log` in the folder that "Open Log Folder" on the Settings screen opens
  (on Windows: `%APPDATA%\TagGame\logs\godot.log`)
- What you were doing when it happened (hosting or joining, etc.)

---

## 掲載時の注意(プレースホルダ)

- タイトルは「Reverse Tag!」。本文はタイトル名を書かずに成立させてあるので、ページのタイトル欄にだけ入れればよい。
- 本文の区切りには em dash(—)ではなくハイフン(-)を使った。ゲーム内の英訳も、同梱フォントに em dash が
  無いためハイフンで書いており、それに揃えた(ストアのページ自体はフォントの制約を受けない)。
- 日本語版の文面を直したら、この英語版も同じ箇所を直すこと(構成は1対1で対応している)。
