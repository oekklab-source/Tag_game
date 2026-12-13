# 公開用スクリーンショット 撮影・選定仕様

## 概要
itch.io掲載用のスクリーンショット。**生成物ではなく実機の撮影物**のため、
画像生成ツールへは委譲せずClaude Codeが既存の`tests/uishot.tscn`から自給する。

## 撮影手段
```
godot --path . res://tests/uishot.tscn -- --shots <出力先フォルダ>
```
**headless不可・windowed必須**(CLAUDE.mdの「テストの流し方」の但し書きどおり、
`_shot()`が`RenderingServer.frame_post_draw`を待つため)。

出力される9枚: title / lobby / lobby_picked / playing / emote / result /
ranking_dialog / room_match_dialog / migration_overlay
([tests/uishot.gd](../../../tests/uishot.gd)参照)。

## 枚数・選定案
itch.io推奨は3〜5枚。今の5枚と、撮り方:

1. タイトル画面(`title.png`)
2. 逃走者視点(`playing.png`、おにが飛びかかってくる瞬間。Web版の OGP 画像にも使う)
3. おに視点(`hunter.png`、オーラの付いた逃走者が見える)
4. Reverse Tag の対戦中(`reverse_tag.png`、両チームが画面に入っている)
5. きせかえ(`costume.png`)

2026-12-13 に 0.9.2 の画面(役割の帯とオーラ)で撮り直した。ショップは、ジェムを売らない版でも
「ジェムを購入」ボタンが写り、ストアの「ジェムは販売していません」と食い違うので使わない。

`tests/uishot.gd` の `playing` はカウントダウン中で相手が写らないので、2〜4は一時シーンで
ソロのラウンドを始め、CPU を画面に入る位置へ置いて撮った。CPU を逃走者にする
`GameManager.debug_cpu_runner` を使うと左下に「デバッグ:」の行が出るので、撮る前に隠すこと。
名前・レート・戦績は下の理由でダミーにした。

## 写り込みの禁止事項(公開前に必ず確認)
- 招待リンク行(`InviteRow`)に実トンネルURL(`?s=xxxx.trycloudflare.com`)が写っていないか
- 実プレイヤー名・EOSのID・フレンドコードが写っていないか
- レートの実値が写っていないか。`tests/uishot.gd` は開発機の実プロフィールを読むので、そのまま撮ると
  タイトルとロビーに実際の名前とレートが出る。撮影の前に `ProfileManager.player_name` と `rating` を
  メモリ上でダミーに置き換える(`save_guard` があるので実セーブには残らない)
- `tests/uishot.gd`の標準実行では`NetworkManager.public_address`を設定しないため
  `lobby.png`に招待リンク行自体が出ない想定だが、撮影時に目視で再確認すること

## 出力・コミット手順
`tests/shots/`は`.gitignore`対象のため、公開用に選んだものだけを
`docs/concept/store/screenshots/`へコピーしてコミットする。

## 既知の制約
ホバー/フォーカス時の見た目は、合成マウス座標を使わない限り撮影できない
(過去の切断事故のため使わない方針、[[feedback_gui_automation_this_project]])。
ストア用スクリーンショットには静止状態の画で十分なため、この制約は問題にならない。
