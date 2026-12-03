extends Control

## オンラインルームマッチダイアログ(EOS Lobbies)。
## ロビーの作成、検索（②レート帯フィルタ・おまかせマッチ）、参加
## および WebSocket 直結（従来のトンネル/LAN接続）をサポート。
## 部屋のモードは「通常（レーティング戦）」と「Reverse Tag（レート対象外）」の2つ。
## モードは作成時に選んでロビー属性 "mode" に載せ、部屋ごとに固定する(eos_manager.gd の create_lobby())。

signal closed

@onready var room_list_container: VBoxContainer = $Panel/VBox/TabContainer/LobbyList/Scroll/ListContainer
@onready var refresh_btn: Button = $Panel/VBox/TabContainer/LobbyList/TopRow/RefreshButton
@onready var tier_filter: OptionButton = $Panel/VBox/TabContainer/LobbyList/TopRow/TierFilter
@onready var mode_filter: OptionButton = $Panel/VBox/TabContainer/LobbyList/TopRow/ModeFilter
@onready var quick_match_btn: Button = $Panel/VBox/TabContainer/LobbyList/TopRow/QuickMatchButton
@onready var quick_match_cancel_btn: Button = $Panel/VBox/TabContainer/LobbyList/TopRow/QuickMatchCancelButton
@onready var create_open_btn: Button = $Panel/VBox/TabContainer/LobbyList/TopRow/CreateOpenButton
@onready var status_label: Label = $Panel/VBox/StatusRow/StatusLabel
@onready var spinner := $Panel/VBox/StatusRow/Spinner

# ルーム作成タブ
@onready var room_name_edit: LineEdit = $Panel/VBox/TabContainer/CreateRoom/NameRow/RoomNameEdit
@onready var max_members_spin: SpinBox = $Panel/VBox/TabContainer/CreateRoom/MaxRow/MaxMembersSpin
@onready var mode_option: OptionButton = $Panel/VBox/TabContainer/CreateRoom/ModeRow/ModeOption
@onready var my_tier_label: Label = $Panel/VBox/TabContainer/CreateRoom/TierRow/MyTierLabel
@onready var tier_lock_check: CheckBox = $Panel/VBox/TabContainer/CreateRoom/TierRow/TierLockCheck
@onready var do_create_btn: Button = $Panel/VBox/TabContainer/CreateRoom/CreateButton

# ダイレクト接続タブ (WebSocket / LAN)
@onready var direct_addr_edit: LineEdit = $Panel/VBox/TabContainer/DirectConnect/AddrRow/DirectAddrEdit
@onready var direct_join_btn: Button = $Panel/VBox/TabContainer/DirectConnect/DirectJoinButton
@onready var direct_host_btn: Button = $Panel/VBox/TabContainer/DirectConnect/DirectHostButton

@onready var close_btn: Button = $Panel/VBox/BottomRow/CloseButton
@onready var tabs: TabContainer = $Panel/VBox/TabContainer
@onready var panel: PanelContainer = $Panel
@onready var title_icon: TextureRect = $Panel/VBox/Title

## TierFilter の選択肢。0=自分の帯のみ, 1=自分の帯±1, 2=すべて
const FILTER_LABELS := ["自分のレート帯のみ", "近いレート帯まで(±1)", "すべて表示"]
## ModeFilter / ModeOption の選択肢。添字1が Reverse Tag
const MODE_LABELS := ["通常（レート戦）", "Reverse Tag（レート対象外）"]
const MODE_REVERSE_TAG := 1
## Reverse Tag を選んでいる間の画面の色とアイコン。プルダウンだけでは今のモードが分かりにくいので、
## 画面全体の色で見分けられるようにする(KAN-100)。枠の色は一覧の [Reverse Tag] と同じ TEAM_COLORS[1]
const REVERSE_TAG_BG := Color(0.2, 0.12, 0.07, 0.95)
const REVERSE_TAG_ICON := preload("res://ui/logo/reverse_tag_mark.png")

## H-05: おまかせマッチの検索間隔・タイムアウト
const QUICK_MATCH_RETRY_INTERVAL := 3.0
const QUICK_MATCH_TIMEOUT := 20.0

var _all_lobbies: Array = []

## H-05: おまかせマッチの進行状態。_quick_match_tokenは実行中ループの世代識別子で、
## 中断/クローズ/多重起動のたびにインクリメントし、古いループがチェックポイントで
## 気づいて静かに終了できるようにする
var _quick_match_active := false
var _quick_match_token := 0

## _apply_mode_look() が書き換える枠のスタイル(シーンの SubResource を直接いじらないよう複製を持つ)と、
## 通常モードに戻すときの元の色・アイコン
var _panel_style: StyleBoxFlat
var _classic_border: Color
var _classic_bg: Color
var _classic_icon: Texture2D


func _ready() -> void:
	# タブ名を行動ベースの日本語にする(H-09)。ノード名(LobbyList/CreateRoom/DirectConnect)や
	# @onreadyパス、tabs.current_tab = ... の代入は変更しない
	tabs.set_tab_title(0, tr("部屋をさがす"))
	tabs.set_tab_title(1, tr("部屋をつくる"))
	tabs.set_tab_title(2, tr("リンクで参加"))
	refresh_btn.pressed.connect(_on_refresh_pressed)
	create_open_btn.pressed.connect(_on_create_open_pressed)
	do_create_btn.pressed.connect(_on_do_create_pressed)
	direct_join_btn.pressed.connect(_on_direct_join_pressed)
	direct_host_btn.pressed.connect(_on_direct_host_pressed)
	close_btn.pressed.connect(_on_close_pressed)
	quick_match_btn.pressed.connect(_on_quick_match_pressed)
	quick_match_cancel_btn.pressed.connect(_on_quick_match_cancel_pressed)
	# H-05: 中断ボタン・_on_close_pressed()のhide()・その他のhide()経路すべてを、
	# visible変化を監視する単一のキャンセル処理に統一する
	visibility_changed.connect(_on_visibility_changed)
	tier_filter.item_selected.connect(func(_i): _render_lobbies())

	for label in FILTER_LABELS:
		tier_filter.add_item(tr(label))
	for label in MODE_LABELS:
		mode_filter.add_item(tr(label))
		mode_option.add_item(tr(label))
	mode_filter.item_selected.connect(func(_i): _on_mode_filter_changed())
	mode_option.item_selected.connect(func(_i): _on_mode_option_changed())
	_panel_style = (panel.get_theme_stylebox("panel") as StyleBoxFlat).duplicate()
	panel.add_theme_stylebox_override("panel", _panel_style)
	_classic_border = _panel_style.border_color
	_classic_bg = _panel_style.bg_color
	_classic_icon = title_icon.texture
	tabs.tab_changed.connect(func(_t): _apply_mode_look())

	EosManager.lobby_match_list.connect(_on_lobbies_received)
	EosManager.lobby_created.connect(_on_lobby_created)
	EosManager.lobby_joined.connect(_on_lobby_joined)

	# ③EOSGはブラウザのWASMサンドボックス上では動作しない（恒久的な制約）。
	# Web版では「ルームマッチ」タブを操作できないようにし、代わりに従来通り機能する
	# DirectConnectタブを既定にして、空のタブに取り残されないようにする
	if OS.has_feature("web"):
		quick_match_btn.disabled = true
		refresh_btn.disabled = true
		create_open_btn.disabled = true
		status_label.text = tr("Web版ではオンラインマッチメイキングは利用できません。「DirectConnect」タブをご利用ください。")
		tabs.current_tab = 2


func open() -> void:
	show()
	room_name_edit.text = tr("%sの部屋") % ProfileManager.player_name
	my_tier_label.text = tr("あなたのレート帯: %s") % tr(RankingManager.tier_name(ProfileManager.rating))
	tier_lock_check.button_pressed = false
	_sync_mode_option_to_filter()
	_apply_mode_look()
	if not OS.has_feature("web"):
		_on_refresh_pressed()


func _on_create_open_pressed() -> void:
	# 「部屋をさがす」で選んでいたモードのまま作れるようにする
	_sync_mode_option_to_filter()
	tabs.current_tab = 1


func _searching_reverse_tag() -> bool:
	return mode_filter.selected == MODE_REVERSE_TAG


func _creating_reverse_tag() -> bool:
	return mode_option.selected == MODE_REVERSE_TAG


func _sync_mode_option_to_filter() -> void:
	mode_option.select(mode_filter.selected)
	_on_mode_option_changed()


## Reverse Tag はレートと無関係なので、レート帯での絞り込みを止める
func _on_mode_filter_changed() -> void:
	tier_filter.disabled = _searching_reverse_tag() or _quick_match_active
	_apply_mode_look()
	_render_lobbies()


## Reverse Tag の部屋はレート対象外なので「同じレート帯のみ」は意味を持たない
func _on_mode_option_changed() -> void:
	var reverse := _creating_reverse_tag()
	tier_lock_check.disabled = reverse
	if reverse:
		tier_lock_check.button_pressed = false
	_apply_mode_look()


## 今のタブで選んでいるモードが Reverse Tag か。「リンクで参加」はモードを持たないので常に通常
func _showing_reverse_tag() -> bool:
	match tabs.current_tab:
		0:
			return _searching_reverse_tag()
		1:
			return _creating_reverse_tag()
	return false


func _apply_mode_look() -> void:
	var reverse := _showing_reverse_tag()
	if reverse:
		var accent: Color = GameManager.team.TEAM_COLORS[1]
		_panel_style.border_color = Color(accent, 0.8)
		_panel_style.bg_color = REVERSE_TAG_BG
		title_icon.texture = REVERSE_TAG_ICON
	else:
		_panel_style.border_color = _classic_border
		_panel_style.bg_color = _classic_bg
		title_icon.texture = _classic_icon


func _on_refresh_pressed() -> void:
	if EosManager._is_searching_lobbies:
		return
	spinner.set_active(true)
	status_label.text = tr("ロビーを検索中...")
	refresh_btn.disabled = true
	EosManager.request_lobby_list()


func _on_lobbies_received(lobbies: Array) -> void:
	# H-05: おまかせマッチのリトライループが能動的にrequest_lobby_list()を呼んでいる間は、
	# このハンドラの通常時の文言/色/refresh_btn再有効化で進行表示を上書きしないようにする
	# (_all_lobbies更新とリスト再描画は検索の副産物として毎回行ってよい)
	if not _quick_match_active:
		spinner.set_active(false)
		refresh_btn.disabled = false
		status_label.text = tr("ロビー一覧を更新しました (%d件)") % lobbies.size()
		# EOS未接続時はrequest_lobby_list()がモックデータを返すため、本物と誤認しないよう明示する
		# (受信のたびに再チェックしないと、リスト到着時にこの注記が上の行で上書きされて消える)
		if not EosManager.is_eos_available:
			status_label.text = tr("EOSに接続されていないため、ロビー一覧はサンプル表示です。")
			status_label.add_theme_color_override("font_color", Color(1.0, 0.75, 0.4))
		else:
			status_label.remove_theme_color_override("font_color")
	_all_lobbies = lobbies
	_render_lobbies()


## ②選択中のフィルタとレート差で絞り込み・並べ替えて描画する
func _render_lobbies() -> void:
	for child in room_list_container.get_children():
		child.queue_free()

	var my_rating := ProfileManager.rating
	var reverse := _searching_reverse_tag()
	# 0=自分の帯のみ, 1=±1帯, 2=すべて(実質無制限)。Reverse Tag はレート対象外なので常にすべて
	var tolerance := 2 if reverse else tier_filter.selected

	var visible_lobbies: Array = []
	for lobby in _all_lobbies:
		if bool(lobby.get("reverse_tag", false)) != reverse:
			continue
		var host_rating := int(lobby.get("host_rating", 1500))
		if tolerance < 2 and not RankingManager.is_rating_compatible(host_rating, my_rating, tolerance):
			continue
		visible_lobbies.append(lobby)
	if reverse:
		# 人の多い部屋ほど早く始まるので上に出す
		visible_lobbies.sort_custom(func(a, b):
			return int(a.get("members", 1)) > int(b.get("members", 1))
		)
	else:
		visible_lobbies.sort_custom(func(a, b):
			return absi(int(a.get("host_rating", 1500)) - my_rating) < absi(int(b.get("host_rating", 1500)) - my_rating)
		)

	if visible_lobbies.is_empty():
		var empty_lbl := Label.new()
		empty_lbl.text = tr("条件に合うロビーがありません。フィルタを緩めるか「部屋を作成」してください。")
		empty_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		room_list_container.add_child(empty_lbl)

		var empty_create_btn := Button.new()
		empty_create_btn.text = tr("部屋を作成する")
		empty_create_btn.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
		empty_create_btn.pressed.connect(_on_create_open_pressed)
		room_list_container.add_child(empty_create_btn)
		return

	for lobby in visible_lobbies:
		room_list_container.add_child(_build_lobby_row(lobby, my_rating))


func _build_lobby_row(lobby: Dictionary, my_rating: int) -> Control:
	var host_rating := int(lobby.get("host_rating", 1500))
	var tier_name := tr(RankingManager.tier_name(host_rating))
	var tier_color := RankingManager.tier_color(host_rating)
	var reverse := bool(lobby.get("reverse_tag", false))

	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 12)

	var tier_lbl := Label.new()
	tier_lbl.custom_minimum_size = Vector2(72, 0)
	if reverse:
		# レート対象外の部屋なので、ホストのレート帯ではなくモードを出す
		tier_lbl.text = "[Reverse Tag]"
		tier_lbl.auto_translate_mode = Node.AUTO_TRANSLATE_MODE_DISABLED
		tier_lbl.add_theme_color_override("font_color", GameManager.team.TEAM_COLORS[1])
	else:
		tier_lbl.text = "[%s]" % tier_name
		tier_lbl.add_theme_color_override("font_color", tier_color)

	var name_lbl := Label.new()
	name_lbl.text = str(lobby.get("name", "Room"))
	name_lbl.auto_translate_mode = Node.AUTO_TRANSLATE_MODE_DISABLED  # 部屋名は利用者の入力(L-09)
	name_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL

	var count_lbl := Label.new()
	count_lbl.text = tr("%d / %d人") % [lobby.get("members", 1), lobby.get("max_members", 8)]

	var gap_lbl := Label.new()
	var gap := host_rating - my_rating
	if not reverse and absi(gap) >= 50:
		gap_lbl.text = tr("レート差 %+d") % gap
		gap_lbl.add_theme_color_override("font_color", Color(1.0, 0.75, 0.4))
	if lobby.get("tier_lock", false):
		gap_lbl.text += tr(" 🔒同帯限定") if not gap_lbl.text.is_empty() else tr("🔒同帯限定")

	var join_btn := Button.new()
	join_btn.text = tr("参加")
	var lobby_id := String(lobby.get("id", ""))
	# ②tier_lock部屋はホスト側でもレート帯不一致を拒否するが、参加してから弾かれるより
	# ここで先に止めた方が体験がよい(拒否RPCは「フィルタをすり抜けた場合の保険」として残る)
	if lobby.get("tier_lock", false) and not RankingManager.is_rating_compatible(host_rating, my_rating, 0):
		join_btn.disabled = true
		join_btn.tooltip_text = tr("このロビーは同じレート帯のみ参加できます")
	join_btn.pressed.connect(func():
		spinner.set_active(true)
		status_label.text = tr("ロビーに参加中...")
		NetworkManager.eos_lobby_reverse_tag = reverse
		EosManager.join_lobby(lobby_id)
	)

	row.add_child(tier_lbl)
	row.add_child(name_lbl)
	row.add_child(count_lbl)
	row.add_child(gap_lbl)
	row.add_child(join_btn)
	return row


## H-05: request_lobby_list()を能動的に呼び出し、その結果(lobby_match_list)を待つ。
## モック分岐(EOS未接続)はrequest_lobby_list()の呼び出し中に同期的にemitするため、
## 素朴に「呼んでからawait」すると登録がemitより後になり永久に待ってしまう
## (tests/test_eos_lobby_mock.gdの_test_request_lobby_list()と同じ理由でCONNECT_ONE_SHOTを
## 先に張ってから呼ぶ)。実EOS分岐は内部で非同期に待ってから戻るため、
## 戻ってきた時点で既に結果が届いていれば素直にそれを返す
func _await_lobby_list() -> Array:
	var captured := {}
	var cb := func(lobbies: Array) -> void:
		captured["lobbies"] = lobbies
	EosManager.lobby_match_list.connect(cb, CONNECT_ONE_SHOT)
	EosManager.request_lobby_list()
	if captured.has("lobbies"):
		return captured["lobbies"]
	return await EosManager.lobby_match_list


## H-05: 能動的にロビー一覧を検索し続け、空きあり・レート帯適合の部屋が見つかれば参加、
## QUICK_MATCH_TIMEOUT秒見つからなければ新規作成にフォールバックする
func _on_quick_match_pressed() -> void:
	if _quick_match_active:
		return
	_quick_match_active = true
	_quick_match_token += 1
	var token := _quick_match_token
	# 探している途中でモードを変えられないよう、開始時のモードで最後まで通す(ModeFilterもbusy中は無効)
	var reverse := _searching_reverse_tag()
	_set_quick_match_ui_busy(true)
	spinner.set_active(true)
	_show_quick_match_status(tr("マッチング中… 空いている部屋を探しています"))

	var start_ms := Time.get_ticks_msec()
	while true:
		var lobbies: Array = await _await_lobby_list()
		if token != _quick_match_token:
			return  # 中断/クローズ済み。UIは_cancel_quick_match()側が既に戻している
		var best = pick_quick_match_lobby(lobbies, ProfileManager.rating, reverse)
		if best != null:
			_show_quick_match_status(tr("Reverse Tag の部屋に参加中...") if reverse else tr("近いレート帯の部屋に参加中..."))
			NetworkManager.eos_lobby_reverse_tag = reverse
			EosManager.join_lobby(String(best.get("id", "")))
			_finish_quick_match(token)
			return
		if (Time.get_ticks_msec() - start_ms) / 1000.0 >= QUICK_MATCH_TIMEOUT:
			break
		_show_quick_match_status(tr("マッチング中… 空いている部屋を探しています"))
		var waited := 0.0
		while waited < QUICK_MATCH_RETRY_INTERVAL:
			await get_tree().create_timer(0.5).timeout
			if token != _quick_match_token:
				return
			waited += 0.5

	if token != _quick_match_token:
		return
	_show_quick_match_status(tr("空いている部屋が無いので新規作成します..."))
	GameManager.tier_lock_enabled = false
	NetworkManager.eos_lobby_reverse_tag = reverse
	var room_name := tr("%sの部屋(Reverse Tag)") % ProfileManager.player_name if reverse \
		else tr("%sの部屋(%s)") % [ProfileManager.player_name, tr(RankingManager.tier_name(ProfileManager.rating))]
	EosManager.create_lobby(2, 8, room_name)
	_finish_quick_match(token)


## おまかせマッチの参加先を選ぶ。見つからなければnullを返す。
## 通常: ②近いレート帯・空きのある部屋のうちレート差が最小(旧・同期版おまかせマッチと同じ選定基準)。
## Reverse Tag: レート対象外なのでレートは見ず、空きのある部屋のうち人数が最多(早く始まる方へ寄せる)。
## モードの違う部屋は選ばない。tests/test_reverse_tag_lobby.gd から直接呼ぶため static にしてある
static func pick_quick_match_lobby(lobbies: Array, my_rating: int, reverse_tag: bool) -> Variant:
	var best = null
	var best_gap := 999999
	var best_members := -1
	for lobby in lobbies:
		if bool(lobby.get("reverse_tag", false)) != reverse_tag:
			continue
		var members := int(lobby.get("members", 1))
		if members >= int(lobby.get("max_members", 8)):
			continue
		if reverse_tag:
			if members > best_members:
				best_members = members
				best = lobby
			continue
		var host_rating := int(lobby.get("host_rating", 1500))
		if not RankingManager.is_rating_compatible(host_rating, my_rating, 0):
			continue
		var gap := absi(host_rating - my_rating)
		if gap < best_gap:
			best_gap = gap
			best = lobby
	return best


func _finish_quick_match(token: int) -> void:
	if token != _quick_match_token:
		return
	_quick_match_active = false
	_set_quick_match_ui_busy(false)


## リトライ中はRefreshButton/TierFilter/CreateOpenButton/QuickMatchButton自体をdisabledにし、
## 手動Refreshとの二重request_lobby_list()呼び出しリスクを回避する
func _set_quick_match_ui_busy(busy: bool) -> void:
	quick_match_btn.disabled = busy
	quick_match_cancel_btn.visible = busy
	refresh_btn.disabled = busy
	tier_filter.disabled = busy or _searching_reverse_tag()
	mode_filter.disabled = busy
	create_open_btn.disabled = busy


## C-01のオレンジ色オーバーライド(EOS未接続時、_on_lobbies_received参照)が検索の合間に
## 再適用されている可能性があるため、進行表示テキストでは必ず解除する
func _show_quick_match_status(text: String) -> void:
	status_label.text = text
	status_label.remove_theme_color_override("font_color")


func _on_quick_match_cancel_pressed() -> void:
	_cancel_quick_match()


func _on_visibility_changed() -> void:
	if not visible:
		_cancel_quick_match()


func _cancel_quick_match() -> void:
	if not _quick_match_active:
		return
	_quick_match_token += 1
	_quick_match_active = false
	_set_quick_match_ui_busy(false)
	spinner.set_active(false)
	if visible:
		_show_quick_match_status(tr("おまかせマッチを中断しました"))


func _on_do_create_pressed() -> void:
	var r_name := room_name_edit.text.strip_edges()
	var max_m := int(max_members_spin.value)
	spinner.set_active(true)
	status_label.text = tr("ロビーを作成中...")
	GameManager.tier_lock_enabled = tier_lock_check.button_pressed and not _creating_reverse_tag()
	NetworkManager.eos_lobby_reverse_tag = _creating_reverse_tag()
	EosManager.create_lobby(2, max_m, r_name) # lobby_typeはEOS版では無視される(常にPublicAdvertised)


func _on_lobby_created(connect_status: int, _lobby_id: String) -> void:
	spinner.set_active(false)
	if connect_status == 1:
		status_label.text = tr("ロビーを作成しました！ゲームを開始します。")
		status_label.remove_theme_color_override("font_color")
		# EOS未接続時のcreate_lobby()はEOSに何も登録せず成功を返すだけ(同一PC内のUI確認用)。
		# 成功文言のままだと「他のPCから見えない部屋」を作ったことに本人が気付けない
		# (2026-10-02、eos_credentials.cfgの無いclone直後のPCでホストして実際に詰まった)
		if not EosManager.is_eos_available:
			status_label.text = tr("EOSに接続されていないため、この部屋は他のPCの「部屋をさがす」には表示されません。")
			status_label.add_theme_color_override("font_color", Color(1.0, 0.75, 0.4))
		# ②EOSロビー経由=見知らぬ相手との対戦(通常の部屋はレーティング戦)。鬼のランダム化・
		# レート適用の判定に使う。Reverse Tag の部屋かどうか(eos_lobby_reverse_tag)は作成前に設定済み
		NetworkManager.matched_via_eos_lobby = true
		NetworkManager.start_host(true)
	else:
		status_label.text = tr("ロビーの作成に失敗しました。")


func _on_lobby_joined(lobby_id: String, _permissions: int, _locked: bool, response: int) -> void:
	# ホストがロビーを作成した際にも EOS から lobby_joined が発火するため、ホストは無視する
	if EosManager.is_host:
		return
	if response != 1:
		spinner.set_active(false)
		status_label.text = tr("ロビーへの参加に失敗しました。")
		return
	status_label.text = tr("ロビーに参加しました！ゲームへ接続中...")
	# ②EOSロビー経由=見知らぬ相手との対戦(通常の部屋はレーティング戦)。鬼のランダム化・
	# レート適用の判定に使う。Reverse Tag の部屋かどうか(eos_lobby_reverse_tag)は参加前に設定済みで、
	# 参加者もホスト引き継ぎで新ホストになったときにモードを入れ直すために持っておく
	NetworkManager.matched_via_eos_lobby = true
	if EosManager.is_eos_available:
		var addr := await EosManager.await_host_addr(lobby_id)
		if addr.is_empty():
			spinner.set_active(false)
			status_label.text = tr("ホストの準備が完了していません。少し待ってから再度お試しください。")
			return
		NetworkManager.start_client(addr)
	else:
		# オフラインモック（EOS無効時）。同一マシンでのUI動作確認用に127.0.0.1へ接続する
		var addr := EosManager.get_lobby_data(lobby_id, "host_addr")
		NetworkManager.start_client(addr if not addr.is_empty() else "127.0.0.1")


func _on_direct_join_pressed() -> void:
	var addr = direct_addr_edit.text.strip_edges()
	if addr.is_empty():
		status_label.text = tr("アドレスを入力してください")
		return
	# ②DirectConnect=フレンドのみのプライベート対戦(レーティング無し、鬼は立候補制)
	NetworkManager.matched_via_eos_lobby = false
	NetworkManager.eos_lobby_reverse_tag = false
	NetworkManager.start_client(addr)


func _on_direct_host_pressed() -> void:
	GameManager.tier_lock_enabled = false
	# ②DirectConnect=フレンドのみのプライベート対戦(レーティング無し、鬼は立候補制)
	NetworkManager.matched_via_eos_lobby = false
	NetworkManager.eos_lobby_reverse_tag = false
	if NetworkManager.start_host(true):
		hide()
	else:
		status_label.text = NetworkManager.last_error


func _on_close_pressed() -> void:
	closed.emit()
	hide()
