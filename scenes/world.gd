extends Node3D

## ゲーム本体シーン。ピアの生成、プレイヤーのスポーン/デスポーンを担当する。
## クライアントはこのシーンを読み込んでから接続するため、
## MultiplayerSpawner のレプリケーションを取りこぼさない。

const PLAYER_SCENE := preload("res://scenes/player.tscn")
const CPU_SCENE := preload("res://scenes/cpu_hunter.tscn")
const CPU_RUNNER_SCENE := preload("res://scenes/cpu_runner.tscn")
const BANANA_SCENE := preload("res://scenes/gimmicks/banana.tscn")
const BLOCK_SCENE := preload("res://scenes/gimmicks/placed_block.tscn")
const INITIAL_SPAWN_RADIUS := 6.0
## 黄金角。連番で回すと、何人目でも既存の湧き点から最も離れた角度になる
const SPAWN_ANGLE_STEP := 2.39996
## 既存のキャラとこれ以上離れていれば湧いてよい（カプセル直径 0.7 の3倍弱）
const SPAWN_MIN_GAP := 2.0
## 混み合ったとき外側のリングへ逃がす幅。world_builder の SPAWN_CLEARANCE(10.0) と
## CORRIDOR_HALF(9.0) の内側に収めるので、遮蔽ブロックの中に湧くことはない
const SPAWN_RING_STEP := 1.5

var _cpu_counter := 0
var _drop_counter := 0
var _spawn_slot := 0

@onready var players: Node3D = $Players
@onready var nav_region: NavigationRegion3D = $NavRegion
@onready var map: Node3D = $NavRegion/Map
@onready var gimmicks: Node3D = $NavRegion/Gimmicks
@onready var decor: Node3D = $Decor
@onready var items: Node3D = $Items


func _ready() -> void:
	# マップは全ピアが同じテーブルから構築する（形状はベイクより先に存在させる）
	WorldBuilder.build(map, gimmicks, decor)
	# スマホのブラウザだけ、3D の解像度・グロー・影を軽くする(発熱対策。PC では何もしない)。
	# 画面を回すと短い辺が変わるので、そのたびに描画倍率を計算し直す。
	# 接続先はこのノードのメソッドなので、world が消えれば接続も一緒に消えて積み重ならない
	if PhonePerf.apply_world($WorldEnvironment, get_viewport()):
		get_viewport().size_changed.connect(_on_viewport_resized)
	if NetworkManager.mode == NetworkManager.Mode.NONE:
		# エディタから world.tscn を直接実行した場合はホストとして動かす
		NetworkManager.mode = NetworkManager.Mode.HOST
	if NetworkManager.setup_peer() != OK:
		return
	if multiplayer.is_server():
		# CPU 鬼の経路探索用ナビメッシュはホスト側でのみ必要
		var t0 := Time.get_ticks_msec()
		nav_region.bake_finished.connect(
			func() -> void: print("navmesh bake: %d ms" % (Time.get_ticks_msec() - t0)),
			CONNECT_ONE_SHOT)
		nav_region.bake_navigation_mesh()
		multiplayer.peer_connected.connect(_on_peer_connected)
		multiplayer.peer_disconnected.connect(_on_peer_disconnected)
		_spawn_player(1)
		GameManager.broadcast_my_profile()
		# ⑨ホストマイグレーション中でなければ無害(no-op)。マイグレーション中なら
		# 新ホストとしてのシーン起動が完了したのでオーバーレイを閉じる
		NetworkManager.finish_migration_if_active()
		# EOSロビーの Reverse Tag の部屋。最初のホストも引き継ぎ後の新ホストもここで入れる
		# (引き継ぎでは GameManager.reset() がモードを消している)。後から来た人には sync_to_peer() が届ける
		if NetworkManager.matched_via_eos_lobby and NetworkManager.eos_lobby_reverse_tag:
			GameManager.team.set_enabled(true)
		# ⑨引き継ぎ前のラウンドがあれば、生存者の再接続を待って再開する(無ければno-op)
		GameManager.begin_resume_if_pending()
	else:
		# ②④ 接続が確立してから自分のプロフィール（レート/ティア/コスチューム）を
		# ホストへ報告する。setup_peer() 直後はまだハンドシェイク中のことがあるため待つ。
		# multiplayer は world.tscn を跨いで生き続ける SceneTree 側のオブジェクトなので、
		# ONE_SHOT にしないと再入室のたびに接続が積み重なってしまう
		var _on_connected_to_server := func() -> void:
			GameManager.broadcast_my_profile()
			# ⑨マイグレーション中でなければ無害。新ホストへの再接続が確立したので閉じる
			NetworkManager.finish_migration_if_active()
		multiplayer.connected_to_server.connect(_on_connected_to_server, CONNECT_ONE_SHOT)


func _on_viewport_resized() -> void:
	PhonePerf.apply_3d_scale(get_viewport())


func _unhandled_input(event: InputEvent) -> void:
	# 着せ替え/ショップ/フレンドをオーバーレイ表示中は、そちらのUI操作中に
	# R/Tab/Enterのロビーショートカットが裏で誤爆しないようにする
	if GameManager.lobby_overlay_open:
		return
	if event.is_action_pressed("start_round") and multiplayer.is_server():
		GameManager.request_start_round()
	elif event.is_action_pressed("toggle_role") and GameManager.team.enabled:
		# Reverse Tag では R は希望チームの切替（おまかせ -> A -> B）
		GameManager.team.cycle_my_team()
	elif event.is_action_pressed("toggle_role") and not NetworkManager.matched_via_eos_lobby:
		# 役割の立候補は全ピアができる（逃走者の枠は1つなので奪い合いになる）。
		# ②EOSロビー経由(レーティング戦)は鬼をランダム化するため立候補自体を無効にする
		GameManager.toggle_my_role()
	elif event.is_action_pressed("cycle_runner") and multiplayer.is_server() \
			and not NetworkManager.matched_via_eos_lobby and not GameManager.team.enabled:
		GameManager.cycle_wanted_runner()


func _on_peer_connected(id: int) -> void:
	# 版数の照合が最初。食い違ったまま進むと「つながっているのに同期しない」になる
	GameManager.begin_version_check(id)
	var pos := _spawn_player(id)
	# 選んだ湧き位置は本人にだけ RPC で伝える（理由は _spawn_player を参照）
	GameManager.place_player.rpc_id(id, pos)
	GameManager.sync_to_peer(id)
	GameManager.notify_resume_pending(id)


func _on_peer_disconnected(id: int) -> void:
	var p := players.get_node_or_null(str(id))
	# ⑦レーティング戦で逃げる役が対戦中に切断した場合はCPUに代行させる(暫定実装、
	# 既存のcpu_runner.gdをそのまま流用)。ノードを破棄する前に判定・位置取得する
	var takeover := GameManager.should_cpu_takeover_runner(id)
	var last_pos: Vector3 = p.position if p else Vector3.ZERO
	if p:
		p.queue_free()
	# Reverse Tag は同じチーム・同じ役の CPU で穴を埋める（レート対象外なので精算は無い）
	GameManager.team.on_peer_left(id, last_pos)
	if takeover:
		spawn_cpu_runner(last_pos)
	GameManager.on_player_left(id, takeover)


## 湧き位置を決めてプレイヤーを生成し、その座標を返す。
##
## sync_position を add_child より前に入れるのは、MultiplayerSpawner の
## スポーン状態に乗せて**他ピアから見た位置**を正しくするため。
## ただしスポーン状態は「送り手が権威を持つ同期ノード」の分しか配られず、
## プレイヤーの権威は本人にあるので、**本人にだけはこの座標が届かない**
## （本人の画面では原点に出る = 先に居た人と重なる）。
## そのため呼び出し側が place_player でもう一度本人へ伝える。
func _spawn_player(id: int) -> Vector3:
	var player: CharacterBody3D = PLAYER_SCENE.instantiate()
	player.name = str(id)
	player.position = _free_spawn_point()
	player.sync_position = player.position
	players.add_child(player)
	return player.position


## 既存のキャラと重ならない湧き位置。
##
## 重なったまま出すと CharacterBody3D 同士は move_and_slide() で押し合えないため、
## 横に重なれば楔状に固まって動けず、相手の頭に乗れば接地扱いで重力が止まり
## 空中に浮いたままになる（CharacterSeparation はその保険であって、
## そもそも重ねないのがここの仕事）。
func _free_spawn_point() -> Vector3:
	var p := Vector3.ZERO
	for attempt in 16:
		var angle := _spawn_slot * SPAWN_ANGLE_STEP
		var radius := INITIAL_SPAWN_RADIUS + float(attempt / 8) * SPAWN_RING_STEP
		_spawn_slot += 1
		# 地面の高さがゾーンごとに違うため、高めから落として着地させる
		p = Vector3(cos(angle) * radius, 4.0, sin(angle) * radius)
		if _is_clear(p):
			break
	return p


func _is_clear(p: Vector3) -> bool:
	for n in players.get_children():
		if Vector2(n.position.x - p.x, n.position.z - p.z).length() < SPAWN_MIN_GAP:
			return false
	return true


## プレイヤーの置きアイテム。GameManager.request_drop（ホスト）から呼ばれる
## thrower_name はサーバー内だけで持つ投げ手のノード名（Reverse Tag の幽霊の復活判定用）。
## RPC の request_drop は変えず、人間は送信元の peer_id から、CPU は自分の名前を渡す
func spawn_dropped_item(kind: int, pos: Vector3, yaw: float,
		launch_velocity := Vector3.ZERO, thrower_id := -1, thrower_name := "") -> void:
	_drop_counter += 1
	var scene := BANANA_SCENE if kind == Player.Item.BANANA else BLOCK_SCENE
	var n: Node3D = scene.instantiate()
	n.name = "Drop%d" % _drop_counter
	n.position = pos
	n.rotation.y = yaw
	if kind == Player.Item.BANANA:
		n.launch_velocity = launch_velocity
		var thrown := launch_velocity.length_squared() > 0.01
		n.thrower_peer_id = thrower_id if thrown else -1
		if thrown:
			n.thrower_name = thrower_name if not thrower_name.is_empty() else str(thrower_id)
			n.thrown_by_ghost = GameManager.in_team_round() \
				and GameManager.team.is_ghost_name(n.thrower_name)
	items.add_child(n)


## ソロモード時に GameManager（ホスト）から呼ばれる
func spawn_cpu_hunter(pos: Vector3) -> void:
	_cpu_counter += 1
	var cpu: CharacterBody3D = CPU_SCENE.instantiate()
	cpu.name = "CPU%d" % _cpu_counter
	cpu.position = pos
	cpu.sync_position = pos
	players.add_child(cpu)

## デバッグモード時に GameManager（ホスト）から呼ばれる
func spawn_cpu_runner(pos: Vector3) -> void:
	_cpu_counter += 1
	var cpu: CharacterBody3D = CPU_RUNNER_SCENE.instantiate()
	cpu.name = "CPURunner%d" % _cpu_counter
	cpu.position = pos
	cpu.sync_position = pos
	players.add_child(cpu)


## Reverse Tag 用。team_mode.gd（ホスト）から呼ばれ、チームの印を付けた CPU を出す。
## 鬼と逃げは別のシーンなので、入れ替えのたびにここで反対の役に作り直される。
## 名前に通し番号を付けるのは、消えた CPU と同じ名前で出すと MultiplayerSpawner が
## 他ピアで消す前の古いノードと取り違えるため
func spawn_team_cpu(as_hunter: bool, team: int, pos: Vector3) -> String:
	_cpu_counter += 1
	var cpu: CharacterBody3D = (CPU_SCENE if as_hunter else CPU_RUNNER_SCENE).instantiate()
	cpu.name = "CPU%s%d" % ["AB"[team], _cpu_counter]
	cpu.team = team
	cpu.position = pos
	cpu.sync_position = pos
	players.add_child(cpu)
	return String(cpu.name)
