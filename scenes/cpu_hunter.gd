extends CharacterBody3D

const CPU_NAV_ASSIST := preload("res://scenes/cpu_nav_assist.gd")
const STUCK_ESCAPE := preload("res://scenes/stuck_escape.gd")

## ソロモード用の CPU 鬼。ロジックはホスト（サーバ）でのみ動作し、
## 位置・回転は MultiplayerSynchronizer で途中参加者にも配信される。
##
## 逃走者の位置は**知らない**。人間の鬼とまったく同じ情報しか持たず、3状態で動く:
##   CHASE       自分が視認している -> 追跡役は直接、他は逃走方向を塞ぐ位置へ
##   INVESTIGATE 誰かが通報したゾーンがある -> 現地か、その隣（逃げ道）を張る
##   PATROL      情報なし -> 長く見ていないゾーンを分担して掃く
## 視認判定は GameManager に一本化してあり、ここでレイは飛ばさない。
##
## 「どのゾーンを誰が担当するか」「包囲のどの角度を持つか」も自分では決めず、
## GameManager.squad（HunterSquad）に問い合わせる。個体が勝手に決めると
## 全員が同じゾーンへ重なり、同じ側から追ってしまう。

## 脚は人間の鬼とまったく同じにする。鬼が強い理由を「足が速いから」ではなく
## 「見つける・読む・詰めるのが上手いから」に一本化するため。
## この結果、直線で逃げ続ける相手には**原理的に追いつけない**。捕獲力はすべて
## 早期発見・先読み・挟み込み・退路封鎖から来る。
## 弱すぎると感じた時に最初に戻すレバーがここ（Player.BASE_SPEED の定数倍にする）。
## 鬼の人数による減速（GameManager.hunter_speed_mult）も人間の鬼と同じ条件で掛かる
const SPEED := Player.BASE_SPEED
## 巡航の上に乗せる全力。人間の鬼・逃走者と同じ 10.5 m/s
const DASH_SPEED := Player.BASE_SPEED * Player.DASH_MULT
## 消費・回復・復帰だけでなく総量も player.gd と同じにする。
## 経済が完全に一致するので「どれくらい粘れるか」の読みが両者で食い違わない
const STAMINA_MAX := Player.STAMINA_MAX
const STAMINA_DRAIN := Player.STAMINA_DRAIN
const STAMINA_REGEN := Player.STAMINA_REGEN
const STAMINA_RECOVER := Player.STAMINA_RECOVER
## 見えていてもこの距離より遠ければ吐かない。追いつく前に切れては意味がない
const DASH_ENGAGE := 34.0
## 通報が入った直後のこの秒数だけは、現地へ全力で急行する
const DASH_INTEL_BURST := 6.0

## 進行方向に対して首を振る幅。can_see() はボディの -Z を使うので、
## ここを広げるとそのまま実効視野が広がる（100° -> 約190°）。
## 移動は velocity が別に駆動しているので進路には影響しない
const SCAN_ANGLE := 45.0
const SCAN_RATE := 2.2        # rad/s。速すぎると首がガクガクして見える

## --- アイテムの使用方針 -------------------------------------------------
## 置き物は「自分の背後」に出る（player.gd の BANANA_BEHIND / BLOCK_BEHIND）。
## つまり先回りして逃走者に背を向けて走っている時に置くと、相手の進路に置ける
const ITEM_BEHIND_DOT := -0.3   # 逃走者がこれより後ろにいれば「先回りできている」
const BANANA_RANGE := 12.0
const BLOCK_RANGE_MIN := 8.0
const BLOCK_RANGE_MAX := 18.0
## ロケットは正面へ飛ぶので、逃走者を正面に捉えている時だけ使う
const ROCKET_DOT := 0.87        # 約30°
const ROCKET_RANGE_MIN := 8.0

enum Mind { PATROL, INVESTIGATE, CHASE }

## 捜索中はゾーン中心に立ち止まらず歩き回る。6m壁があると中心からは
## ゾーンの3割程度しか見えず、視野を振って初めて死角が潰れる
const SWEEP_RADIUS := 18.0
const SWEEP_ARRIVE := 4.0
const SWEEP_TIMEOUT := 6.0
## 1つのゾーンを何回掃いたら次へ移るか。多いほど取りこぼしが減るが、
## 鬼3体で9ゾーンを回すため、増やすとマップ一周が目に見えて遅くなる
const SWEEPS_PER_ZONE := 2
## 目的地があるのにほとんど進めていない＝何かに押し付けられている。
## ナビメッシュに焼かれていない設置ブロックが典型だが、壁の角や
## CPU 同士の押し合いでも起きるので汎用の脱出手段として持たせる。
## 検知の閾値は stuck_escape.gd 側で player.gd と共有する
const SIDESTEP_TIME := 1.2
const SIDESTEP_DIST := 6.0
const AIR_STEER := 6.0        # 空中での方向転換（プレイヤーより弱く、慣性を残す）
const REPATH_INTERVAL := 0.15
const TURN_SPEED := 14.0
const DIRECT_CHASE_DIST := 16.0
## 挟み役が持ち場を捨てて直接掴みに行く距離。追跡役(16m)よりずっと短くして、
## 触れる寸前まで逃げ道を塞ぎ続けさせる。長くすると全員が一列に詰まって
## ただの追いかけっこに戻ってしまう
const FLANK_DIRECT_DIST := 7.0
## ダイブで飛びかかる距離。近すぎると走って触った方が速く、
## 遠すぎると空振りして起き上がりの隙を晒すだけになる
const DIVE_MIN := 3.0
const DIVE_MAX := 9.0
## スロープの横腹がこの高さまでなら、ダイブで上に乗れる（DIVE_UP で浮く高さ）。
## これより高い所へ飛ぶと横腹にぶつかるだけで、上の逃走者に永遠に届かない
const DIVE_CLEAR := 0.4
## 頭上の役割ラベルの文字色（体色ではない。理由は player.gd の COLOR_* を参照）
const HUNTER_COLOR := Player.COLOR_HUNTER
## 滑走・ブースト・ロケットの勢いは player.gd と同じ値で扱う
## （鬼だけ勢いが残る/残らないの差が出ると追跡バランスが崩れる）
const GROUND_DRAG := Player.GROUND_DRAG
const STEER_WHILE_FAST := Player.STEER_WHILE_FAST
const SLIP_DRAG := Player.SLIP_DRAG
const SLIDE_STEER := Player.SLIDE_STEER
const SLIDE_MIN_SPEED := Player.SLIDE_MIN_SPEED
const SLIDE_SNAP := Player.SLIDE_SNAP
const WARP_GRACE := Player.WARP_GRACE
## ダイブもプレイヤーと同じ性能にする。鬼だけ速い/遅いと追跡バランスが崩れる
const DIVE_SPEED := Player.DIVE_SPEED
const DIVE_UP := Player.DIVE_UP
const DIVE_RECOVER := Player.DIVE_RECOVER
const DIVE_COOLDOWN := Player.DIVE_COOLDOWN
const DIVE_PITCH := Player.DIVE_PITCH
const NET_SMOOTH := Player.NET_SMOOTH
const NET_SNAP_DIST := Player.NET_SNAP_DIST

## Reverse Tag のチーム（0/1）。-1 = 旧モード。ホストが add_child の前に入れる
## （他ピアでは使わない。表示は GameManager.team.team_of の名前引きで行う）
var team := -1
## Reverse Tag で情報が無い間に掃くゾーン。旧モードの HunterSquad は逃げ1人が前提なので使わない
var _patrol_zone := -1

var buffs := BuffSet.new()
var carry_velocity := Vector3.ZERO
var bumper_bounce_velocity := Vector3.ZERO
var bumper_bounce_left := 0.0
var slide_ride := SlideRide.new()
var warp_lock := 0.0
var warp_grace := 0.0

var diving := false
var dive_recover := 0.0
var dive_cooldown := 0.0
var _slide_dive_recover_pending := false

var stamina := STAMINA_MAX
var exhausted := false
var is_dashing := false
## player.gd と同じ契約。CPU の権威はサーバなのでホスト上だけで進む
var item: int = Player.Item.NONE
var item_lock := 0.0

var _repath_timer := 0.0
var _scan_phase := 0.0
var _mind: int = Mind.PATROL
var _goal := Vector3.ZERO
var _goal_timer := 0.0
var _sweeps_left := 0
var _rng := RandomNumberGenerator.new()
var stun_left := 0.0
## 転んでいる最中か。見た目の Slip モーションに使うのでレプリケートする
## （stun_left はサーバしか持っていないので、そのままでは他ピアで棒立ちになる）
var stunned := false
var _stuck_timer := 0.0
var _stuck_from := Vector3.ZERO
var _sidestep_left := 0.0
var _sidestep_goal := Vector3.ZERO
var _stuck_kick := Vector3.ZERO
var _stuck_kick_left := 0.0

## ホストが書き、他ピアはここへ補間する。詳細は player.gd の同名変数を参照。
## CPU が他ピアから見えるのはソロ戦の途中に誰かが入って来た場合だけだが、
## 位置の扱いはプレイヤーと揃えておく
@export var sync_position := Vector3.ZERO
@export var sync_yaw := 0.0
## 歩行モーション用。player.gd と同じ理由で、受け取る側で位置の変化から
## 割り出さずサーバが実測した値を配る（あちらのコメントを参照）
@export var sync_speed := 0.0
@export var sync_air := false
@export var sync_slide := Vector4.ZERO
@export var sync_respawn_left := 0.0

@onready var agent: NavigationAgent3D = $NavigationAgent3D
@onready var humanoid: Node3D = $Humanoid
@onready var name_label: Label3D = $NameLabel
@onready var role_label: Label3D = $RoleLabel


func _ready() -> void:
	add_to_group("cpu_hunters")
	role_label.text = tr(Player.ROLE_TEXT["hunter"])
	role_label.modulate = HUNTER_COLOR
	name_label.text = name
	if multiplayer.is_server():
		sync_position = position
		sync_yaw = rotation.y
	else:
		position = sync_position
		rotation.y = sync_yaw
	$TagArea.body_entered.connect(_on_tag_area_body_entered)
	# 再経路探索のタイミングを個体ごとに散らす（同フレームに固まらせない）
	_repath_timer = randf() * REPATH_INTERVAL
	_rng.seed = hash(name)
	# 3体が同期して首を振ると死角まで揃ってしまう。位相を個体ごとにずらす
	_scan_phase = _rng.randf() * TAU


func _on_tag_area_body_entered(body: Node3D) -> void:
	if multiplayer.is_server():
		GameManager.report_touch(self, body)


func _process(delta: float) -> void:
	_update_name_label()
	if delta <= 0.0:
		return
	if not multiplayer.is_server():
		_follow_sync(delta)
	humanoid.set_diving(diving)
	humanoid.set_stunned(stunned)
	humanoid.set_respawn(sync_respawn_left)
	humanoid.set_slide(sync_slide, global_rotation.y, delta)
	humanoid.update_motion(sync_speed, not sync_air, delta)
	if diving or stunned or int(sync_slide.x) == SlideRide.Phase.NONE:
		humanoid.rotation.x = lerpf(humanoid.rotation.x,
			DIVE_PITCH if diving else 0.0, minf(delta * 12.0, 1.0))


## 頭上のラベル。名前は味方ハンター（人間）にのみ見せるが、
## 役割は逃走者にも見せる（体色をやめたので、これが唯一の「鬼だ」という手がかり）
func _update_name_label() -> void:
	var playing := GameManager.state == GameManager.State.PLAYING
	if GameManager.in_team_round():
		# Reverse Tag は味方にだけ名前を見せ、チームの色で塗る（player.gd と同じ）
		var t := GameManager.team.team_of_name(String(name))
		name_label.visible = playing and t >= 0 and t == GameManager.team.my_team()
		if t >= 0:
			name_label.modulate = GameManager.team.TEAM_COLORS[t]
		role_label.visible = playing
		return
	name_label.visible = playing and multiplayer.get_unique_id() != GameManager.runner_id
	role_label.visible = playing


func _physics_process(delta: float) -> void:
	if not multiplayer.is_server():
		return

	sync_respawn_left = maxf(0.0, sync_respawn_left - delta)
	buffs.tick(delta)
	warp_lock = maxf(warp_lock - delta, 0.0)
	stun_left = maxf(stun_left - delta, 0.0)
	# 終わるたび必ず false を挟むので、続けて2回転んでも ON_CHANGE の同期が発火する
	stunned = stun_left > 0.0

	# player.gd と同じ。他キャラの頭の上を接地扱いすると重力が止まり、
	# 相手に乗ったまま空中で静止する
	var grounded := is_on_floor() and not CharacterSeparation.on_character(self)

	if warp_grace > 0.0 or not grounded:
		velocity += get_gravity() * delta
	dive_cooldown = maxf(dive_cooldown - delta, 0.0)
	_tick_dive(delta)

	var chasing := (GameManager.state == GameManager.State.PLAYING
		and GameManager.head_start_left <= 0.0
		and stun_left <= 0.0 and sync_respawn_left <= 0.0 and not diving)
	var dir := Vector3.ZERO
	var rise := 0.0
	var wants_dash := false
	item_lock = maxf(item_lock - delta, 0.0)
	if chasing:
		var runner: Node3D = _pick_target()
		# Reverse Tag では標的が見えていなくても巡回・捜索で動き続ける
		if runner or team >= 0:
			# 状態を先に決める。自分の視認 > 共有された通報 > 情報なし
			var mind := Mind.PATROL
			if team >= 0:
				mind = _team_mind(runner)
			elif GameManager.hunter_sees_runner(self):
				mind = Mind.CHASE
			elif GameManager.spotted_zone >= 0:
				mind = Mind.INVESTIGATE
			if mind != _mind:
				_mind = mind
				_repath_timer = 0.0  # 状態が変わったら即座に経路を引き直す
				_goal_timer = 0.0
			_goal_timer -= delta
			_update_goal(runner, delta)
			var assist := CPU_NAV_ASSIST.slide_assist(global_position, _goal)
			if assist["active"]:
				_stuck_timer = 0.0
				_stuck_from = global_position
				_sidestep_left = 0.0
				_stuck_kick_left = 0.0
			else:
				_avoid_stuck(delta)
			if _stuck_kick_left > 0.0:
				add_carry(_stuck_kick)
				_stuck_kick_left -= delta

			var nav_goal: Vector3 = _sidestep_goal if _sidestep_left > 0.0 else assist["target"]
			_repath_timer -= delta
			if _repath_timer <= 0.0:
				_repath_timer = REPATH_INTERVAL
				agent.target_position = nav_goal
			var next: Vector3 = nav_goal if assist["direct"] else agent.get_next_path_position()
			if not assist["direct"] and _xz_dist(global_position, next) < 0.2 \
					and _xz_dist(global_position, nav_goal) > 1.0:
				next = nav_goal
			# 経路がスロープの横腹を通るときは足元から回り込む（KAN-111）
			if not assist["direct"]:
				var detour := CPU_NAV_ASSIST.ramp_detour(global_position,
					agent.get_current_navigation_path(), agent.get_current_navigation_path_index())
				if detour != Vector3.INF:
					next = detour
			# 標的が無い（Reverse Tag で誰も見えていない）間は行き先を仮の標的にする。
			# 距離は INF にして、ダッシュ・アイテム・ダイブの判断が働かないようにする
			var to_runner := (runner.global_position if runner else _goal) - global_position
			var h_dist := Vector2(to_runner.x, to_runner.z).length() if runner else INF
			# 見えている近距離で高低差が小さい、またはナビで到達不能なら直接追跡へ。
			# 挟み役は触れる寸前まで持ち場を保つので、切り替える距離をずっと短くする
			var direct_dist := (DIRECT_CHASE_DIST if team >= 0 or GameManager.squad.is_prime(self)
				else FLANK_DIRECT_DIST)
			# 相手との間にスロープの横腹があるなら、真っすぐ走っても飛びかかっても届かない。
			# これを見ないと、スロープの上で立ち止まるだけで鬼が横腹を押し続ける安全地帯になる
			var line := PackedVector3Array([global_position + to_runner])
			if (_mind == Mind.CHASE and h_dist < direct_dist
					and CPU_NAV_ASSIST.ramp_detour(global_position, line, 0) == Vector3.INF
					and (absf(to_runner.y) < 1.2 or not agent.is_target_reachable())):
				next = runner.global_position
			dir = next - global_position
			rise = dir.y
			dir.y = 0.0
			dir = dir.normalized() if dir.length() > 0.05 else Vector3.ZERO
			dir = CPU_NAV_ASSIST.avoid_bumpers(global_position, dir, get_tree())
			dir = CPU_NAV_ASSIST.boost_assist(global_position, dir, _goal)
			wants_dash = _wants_dash(h_dist)
			_try_use_item(to_runner, h_dist)
			# 見えている逃走者が手頃な距離にいたら飛びかかる。
			# プレイヤーと同じくダイブ中は操作できず、外せば起き上がりの隙を晒す
			if (_mind == Mind.CHASE and grounded and not slide_ride.active()
					and dive_cooldown <= 0.0
					and h_dist > DIVE_MIN and h_dist < DIVE_MAX and absf(to_runner.y) < 2.0
					and CPU_NAV_ASSIST.ramp_detour(global_position, line, 0, DIVE_CLEAR) == Vector3.INF):
				_start_dive(Vector3(to_runner.x, 0.0, to_runner.z))

	_update_stamina(delta, wants_dash)
	var was_sliding := slide_ride.active()
	slide_ride.tick(delta)
	if was_sliding and not slide_ride.active():
		_repath_timer = 0.0
		_goal_timer = 0.0
	var holding_bumper_bounce := bumper_bounce_left > 0.0
	bumper_bounce_left = maxf(bumper_bounce_left - delta, 0.0)

	# プレイヤーと同じく、空中では慣性を保つ（打ち上げ・ブーストが消えないように）
	var speed := (DASH_SPEED if is_dashing else SPEED) \
		* GameManager.hunter_speed_mult() * buffs.get_mult(&"speed")
	var target := Vector2(dir.x, dir.z) * speed
	if sync_respawn_left > 0.0:
		velocity.x = 0.0
		velocity.z = 0.0
	elif holding_bumper_bounce:
		velocity.x = bumper_bounce_velocity.x
		velocity.z = bumper_bounce_velocity.z
	elif slide_ride.active():
		velocity = slide_ride.move(velocity, delta, dir, SLIDE_STEER, SLIDE_MIN_SPEED)
		floor_snap_length = SLIDE_SNAP
	elif slide_ride.phase == SlideRide.Phase.RECOVER and grounded:
		velocity = slide_ride.recover_motion(velocity, target, delta)
		floor_snap_length = 0.1
	elif warp_grace > 0.0:
		# player.gd と同じ理由。ワープ直後の is_on_floor() は1フレーム古く、
		# それを信じると地上の速度上書きが出口の水平速度を消してしまう
		warp_grace = maxf(warp_grace - delta, 0.0)
		if dir != Vector3.ZERO:
			velocity.x = move_toward(velocity.x, target.x, AIR_STEER * delta)
			velocity.z = move_toward(velocity.z, target.y, AIR_STEER * delta)
	elif stun_left > 0.0 and grounded:
		# 転倒中は目標速度がゼロなので、通常の接地処理だと即座に止まってしまう。
		# player.gd と同じく摩擦だけで落として、尻で滑る勢いを残す
		floor_snap_length = 0.1
		var slip := Vector2(velocity.x, velocity.z).move_toward(Vector2.ZERO, SLIP_DRAG * delta)
		velocity.x = slip.x
		velocity.z = slip.y
	elif grounded:
		floor_snap_length = 0.1
		var hv := Vector2(velocity.x, velocity.z)
		if hv.length() > speed + 0.5:
			var keep := hv.normalized() * maxf(hv.length() - GROUND_DRAG * delta, speed)
			if target != Vector2.ZERO:
				keep = keep.lerp(target.normalized() * keep.length(),
					minf(STEER_WHILE_FAST * delta, 1.0))
			velocity.x = keep.x
			velocity.z = keep.y
		else:
			velocity.x = target.x
			velocity.z = target.y
	elif dir != Vector3.ZERO:
		velocity.x = move_toward(velocity.x, target.x, AIR_STEER * delta)
		velocity.z = move_toward(velocity.z, target.y, AIR_STEER * delta)
	if dir != Vector3.ZERO:
		# 捜索中は進行方向から首を振って死角を潰す。can_see() はボディの -Z を
		# 見るので、ここに足すだけで実効視野が広がる（velocity は別なので進路は不変）
		var face := atan2(-dir.x, -dir.z)
		if _mind != Mind.CHASE:
			_scan_phase += SCAN_RATE * delta
			face += sin(_scan_phase) * deg_to_rad(SCAN_ANGLE)
		rotation.y = lerp_angle(rotation.y, face, TURN_SPEED * delta)

	# 重なりをほどく速度は carry_velocity と同じく一時的に足すだけにする。
	# velocity に残すと毎フレーム蓄積して吹き飛ぶ
	var separate := CharacterSeparation.push(self)
	velocity += carry_velocity + separate
	move_and_slide()
	velocity -= carry_velocity + separate
	carry_velocity = Vector3.ZERO

	# 歩行モーションは物理の実測値で駆動する（player.gd と同じ理由）
	sync_speed = Vector2(velocity.x, velocity.z).length()
	sync_air = not grounded
	sync_slide = slide_ride.visual()

	if global_position.y < WorldData.FALL_LIMIT:
		respawn_after_fall()

	sync_position = position
	sync_yaw = rotation.y


## 非権威ピアのみ。詳細は player.gd の同名関数を参照
func _follow_sync(delta: float) -> void:
	if position.distance_squared_to(sync_position) > NET_SNAP_DIST * NET_SNAP_DIST:
		position = sync_position
		rotation.y = sync_yaw
		return
	var w := 1.0 - exp(-delta * NET_SMOOTH)
	position = position.lerp(sync_position, w)
	rotation.y = lerp_angle(rotation.y, sync_yaw, w)


## 状態に応じて目的地を更新する。
## 目的地は「到着したか時間切れの時」だけ差し替え、毎フレーム動かさない
## （動かすと NavigationAgent3D の経路が落ち着かず、その場で震える）
func _update_goal(runner: Node3D, _delta: float) -> void:
	if team >= 0:
		_update_team_goal(runner)
		return
	var squad: HunterSquad = GameManager.squad
	match _mind:
		Mind.CHASE:
			# 追跡役は逃走者そのもの、挟み役は逃走方向を塞ぐ持ち場へ。
			# 割り当ては squad が全鬼をまとめて見て決めている
			_goal = squad.pincer_goal(self, runner)
		Mind.INVESTIGATE:
			# 現地へ入るのは1体だけ。残りは隣のゾーン（逃げ出す先）を張る
			_sweep_zone(squad.watch_zone(self, GameManager.spotted_zone))
		_:
			# 掃き終えたら次の担当を貰う。他の鬼が持っているゾーンは来ない
			if _sweep_zone(squad.search_zone(self)):
				squad.next_search_zone(self)


## Reverse Tag の標的。自チームの誰かに見えている敵の逃げ役のうち最も近い者。
## 旧モードは従来どおり唯一の逃走者
func _pick_target() -> Node3D:
	if team >= 0:
		return GameManager.team.nearest_visible_runner(self)
	return GameManager.get_runner()


## Reverse Tag の状態。自分の目で見ている > 味方が見ている（ミニマップに点が出ている）>
## 最後に見えた場所がまだ新しい > 情報なし
func _team_mind(runner: Node3D) -> int:
	if runner and GameManager.team.sees(self, runner):
		return Mind.CHASE
	if runner or GameManager.team.last_seen_zone(team) >= 0:
		return Mind.INVESTIGATE
	return Mind.PATROL


## Reverse Tag の行き先。味方の目に入っている相手は位置ごと分かる（ミニマップと同じ情報）ので、
## 追跡も捜索も相手そのものへ向かう。見失ったら最後に見えたゾーン、それも古ければ巡回
func _update_team_goal(runner: Node3D) -> void:
	if runner:
		_goal = runner.global_position
		return
	var zone := GameManager.team.last_seen_zone(team)
	if zone >= 0:
		_sweep_zone(zone)
		return
	if _patrol_zone < 0 or _sweep_zone(_patrol_zone):
		_patrol_zone = _rng.randi_range(0, WorldData.ZONE_COUNT - 1)


## 担当ゾーンへ入り、中を掃くように歩き回る。掃き終わったら true。
## ゾーン中心に立っているだけでは6m壁に阻まれて3割ほどしか見えないため、
## 到着後も何度か中を歩かせて死角を潰す
func _sweep_zone(zone: int) -> bool:
	if zone < 0:
		return false
	if WorldData.zone_index(global_position) != zone:
		_goal = WorldData.zone_center(zone)  # まず現地へ
		_goal_timer = SWEEP_TIMEOUT
		_sweeps_left = SWEEPS_PER_ZONE
		return false
	if _goal_timer > 0.0 and _xz_dist(global_position, _goal) >= SWEEP_ARRIVE:
		return false
	_sweeps_left -= 1
	_goal = WorldData.zone_point(zone,
		_rng.randf_range(-SWEEP_RADIUS, SWEEP_RADIUS),
		_rng.randf_range(-SWEEP_RADIUS, SWEEP_RADIUS))
	_goal_timer = SWEEP_TIMEOUT
	# 次の一歩は必ず用意した上で報告する。呼び出し側が担当を替えない
	# INVESTIGATE では、掃き終わってもその場に立ち止まらず掃き続けてほしい
	if _sweeps_left <= 0:
		_sweeps_left = SWEEPS_PER_ZONE
		return true
	return false


## スタミナを吐く価値があるか。ここが鬼の強さの本体で、
## 「見えているから全力」ではなく「今吐けば届くか」で決める
func _wants_dash(h_dist: float) -> bool:
	match _mind:
		Mind.CHASE:
			# 遠いうちに吐いても追いつく前に切れて、肝心の詰めで息が上がる
			return h_dist < DASH_ENGAGE
		Mind.INVESTIGATE:
			# Reverse Tag で味方が見ている相手へ向かう間は、追跡と同じく届く距離でだけ吐く
			if team >= 0:
				return h_dist < DASH_ENGAGE
			# 通報が入った直後だけ全力で急行する。古い情報に全力は出さない
			return GameManager.intel_left > GameManager.INTEL_TIME - DASH_INTEL_BURST
		_:
			return false  # 巡回中は温存して、見つけた時に必ず吐けるようにする


## player.gd の _update_stamina と同じ経済（消費20/s・回復18/s・復帰30）。
## スタミナはレプリケートしない。結果である「速く動くこと」は位置同期で伝わる
func _update_stamina(delta: float, wants: bool) -> void:
	is_dashing = wants and not exhausted and stamina > 0.0 and stun_left <= 0.0
	if is_dashing:
		stamina = maxf(stamina - STAMINA_DRAIN * delta, 0.0)
		if stamina <= 0.0:
			exhausted = true
			is_dashing = false
	else:
		stamina = minf(stamina + STAMINA_REGEN * delta, STAMINA_MAX)
		if exhausted and stamina >= STAMINA_RECOVER:
			exhausted = false


## --- アイテム（？ブロックから渡される） ---------------------------------
## player.gd の give_item と同契約。ルーレットが回りきるまで使えないのも同じで、
## 「中身が見えていないのに使ってくる」という不自然さを避ける
func give_item(id: int) -> void:
	if not is_multiplayer_authority():
		return
	item = id
	item_lock = Player.ITEM_ROULETTE


## 置き物は自分の背後に出るので、「逃走者に背を向けて走っている＝先回りできている」
## 時にだけ置くと相手の進路に置ける。追いかけながら後ろに撒いても無意味。
##
## 条件を「自分が見ている(_mind == CHASE)」にしてはいけない。視界は前方100°しか
## 無いので、背後に置く条件（dot < -0.3 ＝ 107°以上うしろ）と絶対に両立しない。
## 判断には仲間の誰かが見ている(GameManager.spotted)という共有情報を使う。
## 挟み込みが共有情報で動いているのと同じ筋で、先回り役にも目が回ってくる
func _try_use_item(to_runner: Vector3, h_dist: float) -> void:
	if item == Player.Item.NONE or item_lock > 0.0:
		return
	# Reverse Tag では「味方の誰かが見ている」= 標的が居る（h_dist が有限）
	if (team >= 0 and h_dist == INF) or (team < 0 and not GameManager.spotted):
		return
	var flat := Vector2(to_runner.x, to_runner.z)
	if flat.length_squared() < 0.01:
		return
	var fwd := -global_transform.basis.z
	var dot := Vector2(fwd.x, fwd.z).normalized().dot(flat.normalized())
	match item:
		Player.Item.ROCKET:
			# 正面へ飛ぶので、逃走者を正面に捉えて追っている時だけ意味がある
			if dot < ROCKET_DOT or h_dist < ROCKET_RANGE_MIN:
				return
			launch(Vector3(fwd.x, 0.0, fwd.z).normalized() * Player.ROCKET_FORWARD
				+ Vector3(0, Player.ROCKET_UP, 0))
		Player.Item.BANANA:
			if dot > ITEM_BEHIND_DOT or h_dist > BANANA_RANGE:
				return
			_drop_behind(Player.Item.BANANA, Player.BANANA_BEHIND)
		Player.Item.BLOCK:
			# 壁は射程が長い分、バナナより遠い間合いで通路を塞ぐのに使う
			if dot > ITEM_BEHIND_DOT or h_dist < BLOCK_RANGE_MIN or h_dist > BLOCK_RANGE_MAX:
				return
			_drop_behind(Player.Item.BLOCK, Player.BLOCK_BEHIND)
		_:
			return
	item = Player.Item.NONE


## CPU はサーバ上でしか動かないので、player.gd の rpc 分岐は要らず直接呼べる
func _drop_behind(kind: int, back_dist: float) -> void:
	var back := global_transform.basis.z
	GameManager.request_drop(kind,
		global_position + Vector3(back.x, 0.0, back.z).normalized() * back_dist,
		rotation.y)


## player.gd の _tick_dive / _start_dive と同じ契約。
## diving の間は chasing を落として経路追従を止めるので、踏み切った軌道が最後まで残る
func _tick_dive(delta: float) -> void:
	if not diving:
		return
	if slide_ride.sliding_dive():
		dive_recover = 0.0
		return
	if dive_recover > 0.0:
		dive_recover = maxf(dive_recover - delta, 0.0)
		if dive_recover <= 0.0:
			diving = false
	elif is_on_floor():
		dive_recover = Player.DIVE_SLIDE_RECOVER if _slide_dive_recover_pending else DIVE_RECOVER
		_slide_dive_recover_pending = false


func _start_dive(toward: Vector3) -> void:
	velocity = toward.normalized() * DIVE_SPEED
	velocity.y = DIVE_UP
	rotation.y = atan2(-toward.x, -toward.z)
	diving = true
	dive_recover = 0.0
	dive_cooldown = DIVE_COOLDOWN
	_slide_dive_recover_pending = false


## 目的地があるのに進めていないとき、まず直前の衝突法線から抜け出す向きへ
## 一時的にキックする（壁の角で2枚の法線に押し返されているケースはこれで
## 対角線方向へ抜ける）。法線が拾えない時（設置ブロックがまだナビに
## 焼かれていない等）だけ、目的地に対して直角のランダムな側へ逃がす旧来の
## サイドステップへフォールバックする
func _avoid_stuck(delta: float) -> void:
	if _sidestep_left > 0.0:
		_sidestep_left -= delta
		return
	_stuck_timer += delta
	if _stuck_timer < STUCK_ESCAPE.STUCK_TIME:
		return
	var moved := _xz_dist(global_position, _stuck_from)
	_stuck_timer = 0.0
	_stuck_from = global_position
	if moved >= STUCK_ESCAPE.STUCK_DIST:
		return
	var kick := STUCK_ESCAPE.normal_kick(self, SPEED)
	if kick != Vector3.ZERO:
		_stuck_kick = kick
		_stuck_kick_left = STUCK_ESCAPE.KICK_TIME
		_repath_timer = 0.0
		return
	# 目的地の方向に対して直角の、開いている側へ逃がす
	var to_goal := _goal - global_position
	var side := Vector3(-to_goal.z, 0.0, to_goal.x).normalized()
	if _rng.randf() < 0.5:
		side = -side
	_sidestep_goal = global_position + side * SIDESTEP_DIST
	_sidestep_left = SIDESTEP_TIME
	_repath_timer = 0.0


func _xz_dist(a: Vector3, b: Vector3) -> float:
	return Vector2(a.x - b.x, a.z - b.z).length()


## マンホールが「その近道は自分の役に立つか」を判断するために参照する。
## 逃走者の位置ではなく今向かっている場所で判断させること
func get_ai_goal() -> Vector3:
	return _goal


## --- ギミックから呼ばれる API（player.gd と同じ契約） --------------------
## CPU はサーバ権威なので、これらはサーバ上でのみ実行される

func teleport(pos: Vector3) -> void:
	sync_respawn_left = 0.0
	global_position = pos
	sync_position = position
	velocity = Vector3.ZERO
	bumper_bounce_left = 0.0
	buffs.clear()
	# ラウンド開始のテレポートでも呼ばれる。player.gd と同じく息を整えておく
	stamina = STAMINA_MAX
	exhausted = false
	is_dashing = false
	item = Player.Item.NONE
	item_lock = 0.0
	warp_lock = 0.0
	warp_grace = 0.0
	slide_ride.reset()
	sync_slide = Vector4.ZERO
	diving = false
	dive_recover = 0.0
	dive_cooldown = 0.0
	_slide_dive_recover_pending = false
	_repath_timer = 0.0
	_goal_timer = 0.0
	_stuck_kick_left = 0.0


func launch(v: Vector3) -> void:
	slide_ride.reset()
	sync_slide = Vector4.ZERO
	if v.y != 0.0:
		velocity.y = v.y
	velocity.x += v.x
	velocity.z += v.z
	_repath_timer = 0.0
	_stuck_from = global_position
	_stuck_kick_left = 0.0


func hold_bumper_bounce(horizontal: Vector3, duration: float) -> void:
	bumper_bounce_velocity = horizontal
	bumper_bounce_left = duration


## exit_kick は水平方向の勢い。player.gd の warp_to と同じ理由
func warp_to(pos: Vector3, up_vel: float, exit_kick := Vector3.ZERO) -> void:
	global_position = pos
	velocity = Vector3(exit_kick.x, up_vel, exit_kick.z)
	bumper_bounce_left = 0.0
	warp_lock = 0.9
	warp_grace = WARP_GRACE
	slide_ride.reset()
	sync_slide = Vector4.ZERO
	_repath_timer = 0.0  # ワープ直後は経路と目的地を引き直す
	_goal_timer = 0.0
	_stuck_kick_left = 0.0


func apply_boost(mult: float, dur: float, kick: Vector3) -> void:
	buffs.add(&"speed", mult, dur)
	velocity.x += kick.x
	velocity.z += kick.z


func add_carry(v: Vector3) -> void:
	carry_velocity += v


func apply_slide(dir: Vector3, accel: float, cap: float, pitch := 0.0,
		distance_from_bottom := INF, distance_from_top := INF, source_id := 0) -> void:
	if sync_respawn_left > 0.0 or stunned or warp_grace > 0.0 or bumper_bounce_left > 0.0:
		return
	var dive_entry := diving
	if dive_entry:
		dive_recover = 0.0
		_slide_dive_recover_pending = false
		velocity.y = minf(velocity.y, 0.0)
	slide_ride.contact(source_id, dir, pitch, accel, cap, distance_from_bottom,
		distance_from_top, velocity, dive_entry)


func release_slide(source_id: int) -> void:
	var was_dive_sliding := slide_ride.sliding_dive()
	if slide_ride.active():
		_repath_timer = 0.0
		_goal_timer = 0.0
	slide_ride.release(source_id)
	if was_dive_sliding and not slide_ride.sliding_dive():
		_slide_dive_recover_pending = true
	sync_slide = slide_ride.visual()


## バナナを踏んだ時の転倒。？ブロックは CPU に反応しないので、
## CPU が受け取るアイテム系の効果はこれだけ
func apply_stun(seconds: float) -> void:
	slide_ride.reset()
	sync_slide = Vector4.ZERO
	stun_left = maxf(stun_left, seconds)
	stunned = true
	# 水平速度は殺さない。走っていた勢いのまま尻で滑らせる（SLIP_DRAG で減速する）


## 落下復帰専用。ラウンド開始などの通常teleportにはペナルティを付けない。
func respawn_after_fall() -> void:
	if not is_multiplayer_authority():
		return
	teleport(WorldData.respawn_point(self))
	stun_left = 0.0
	stunned = false
	sync_respawn_left = 3.0
