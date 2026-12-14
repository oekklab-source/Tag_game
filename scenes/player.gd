class_name Player
extends CharacterBody3D

const STUCK_ESCAPE := preload("res://scenes/stuck_escape.gd")

## プレイヤーキャラクター。
## 自分が権威を持つインスタンスのみ入力・物理を処理し、
## 位置と回転は MultiplayerSynchronizer が他ピアへ配信する。

## トースト表示用の出来事 ID（hud.gd と共有）
enum Effect { BOOST, WARP, STUN }

## 持ち物アイテム（question_block.gd / hud.gd と共有）。1個だけ持てる
enum Item { NONE, ROCKET, BANANA, BLOCK }

## エモート（hud.gd / humanoid.gd と共有）。文言は固定で、状況で自動的に決まる。
## humanoid.gd の EMOTE_ANIM がこの数値をクリップ名に対応させているので、
## 値を並べ替えたら向こうも直すこと（足すのは必ず末尾）。
## COME 系はラウンド中の挑発3種で、どれが出るかは taunt_style が持つ
enum Emote { NONE, NICE, COME, COME_HIP, COME_COOL }

signal effect_gained(effect: int)
signal item_changed(held: int)

const BASE_SPEED := 7.0       # 160m四方のマップで「歩きゲー」にしないための下限
const DASH_MULT := 1.5        # ダッシュ時 10.5 m/s
const AIR_ACCEL := 14.0       # 空中での方向転換の効き（慣性を残すため小さめ）

## --- ダイブ -------------------------------------------------------------
## この世界に「跳ぶ」手段は無い。段差はスロープ・ジャンプ台・滑り台でしか越えられず、
## 柵を跳び越える抜け道も存在しない。代わりに Space は前方へのダイブになる。
## 鬼が逃走者との距離を一気に詰めて捕まえるための手段（当たり判定は体ごと前へ出る）。
const DIVE_SPEED := 12.0      # ダッシュ(10.5)より速く、滑走(18)より遅い
## わずかに浮くだけ。到達高度は 0.46m で、これで越えられる段差は作っていない
const DIVE_UP := 3.0
const DIVE_RECOVER := 0.55    # 着地後の起き上がり。空振りしたときのリスクがこれ
## 滑り台を最後まで滑った後は、通常の空振りより早く操作へ戻す。
const DIVE_SLIDE_RECOVER := DIVE_RECOVER * 0.5
const DIVE_COOLDOWN := 0.9    # 連打してただの移動手段にさせない
## 見た目の前傾（rad）。前方は -Z なので、X軸まわりは負回転が前倒しになる
const DIVE_PITCH := -1.2

## 通常速度を超えた分の減速 /秒。接地した瞬間に velocity を上書きせず、
## この率で通常速度まで落とす。滑り台の出口・ダッシュパネルの蹴り出し・
## ロケットの着地で得た勢いが「着地の1フレームで消える」のを防ぐ
const GROUND_DRAG := 10.0
const STEER_WHILE_FAST := 3.0 # 通常速度超過中の向き変更の効き
## 転倒中の減速 /秒。通常速度 7.0 m/s なら約0.8秒・約2.7m 尻で滑ってから止まる
const SLIP_DRAG := 9.0

## --- 滑り台 -------------------------------------------------------------
const SLIDE_STEER := 9.0      # 滑走中の左右の寄せ
## 滑走中に設置ブロックへ止められた時だけ保証する横速度。
## 通常滑走の操作感は変えず、入力した側へブロックを回り込めるようにする。
const SLIDE_BLOCK_SIDE_SPEED := 2.0
## 走路上で維持される最低前進速度。毎フレーム強制するので、
## 前フレームの入力で上りに転じても必ず下りへ押し戻される（＝登れない保証）
const SLIDE_MIN_SPEED := 3.5
const SLIDE_SNAP := 0.6       # 滑走中の床スナップ距離。高速降下で床から浮いて跳ねるのを防ぐ
## warp_to() で位置を直接動かした直後、is_on_floor() が1フレーム古い値
## （ワープ前の接地状態）を返す。それを信じて地上の移動制御に入ると、
## 無入力時は目標速度＝ゼロへ即座に上書きされ、出口の水平速度が消える。
## その間は空中と同じ扱いにして、is_on_floor() の値を無視する
const WARP_GRACE := 0.2
const PITCH_MIN := -60.0
const PITCH_MAX := 30.0
## 通常移動中、カメラ軸は動かさず見た目だけを入力方向へ向ける速さ。
## 20rad/s の補間で、およそ0.15秒で新しい向きが読める。
const FACING_TURN_SPEED := 20.0

const STAMINA_MAX := 100.0
const STAMINA_DRAIN := 20.0   # ダッシュ中の消費 /秒（連続5秒ダッシュできる）
const STAMINA_REGEN := 18.0   # 非ダッシュ時の回復 /秒（ダッシュ稼働率 約47%）
const STAMINA_RECOVER := 30.0 # 枯渇後、この値まで回復するとダッシュ再可

## ロケット: 前方へ大きく飛ぶ。ジャンプ(1.38m)では届かない距離を一気に詰める/離す
const ROCKET_FORWARD := 12.0
const ROCKET_UP := 9.0
const BANANA_BEHIND := 3.0    # 足元の後ろこの距離に置く
const BLOCK_BEHIND := 3.0     # バナナと同じ距離。カメラ干渉は壁側を除外して防ぐ
const BANANA_THROW_SPAWN := 1.2
const BANANA_THROW_FORWARD := 8.55  # 以前の5.7m/sの1.5倍
const BANANA_THROW_UP := 12.11      # 投げバナナ用重力と合わせて最高点を約6mにする
const BANANA_CARRY_RATIO := Vector3(1.0, 0.5, 1.0)  # 自キャラ速度を水平100%・上下50%加える
## 取得直後のルーレット時間。この間は中身が確定しておらず使えない（HUD が回して見せる）
const ITEM_ROULETTE := 1.2

## --- エモート -----------------------------------------------------------
## 唯一の意思疎通の手段。文言は固定で、待機中は「ナイス！」、ラウンド中は「カモン！」に
## 自動で決まるので出す操作は F の1キーだけ。移動は止めない（凍結中の鬼も出せる）
const EMOTE_TIME := 2.4      # 吹き出し・モーション・マップの光が出ている長さ
const EMOTE_COOLDOWN := 3.0  # 連打で撒き散らせないようにする
## 自分のカモンの吹き出しの高さ。player.tscn の高さ(2.78)のままだと、文字サイズ「大」「特大」で
## 下へ広がった HUD の ZoneChip（目のアイコン）に隠れる。自分の頭上には名前も役割も出ないので、
## そのぶん下げてよい。ほかのキャラはそれらのラベルと重なるので下げない (KAN-69)
const EMOTE_LABEL_Y_SELF := 2.4
const EMOTE_TEXT := {
	Emote.NICE: "ナイス！",
	Emote.COME: "カモン！",
	Emote.COME_HIP: "カモン！",
	Emote.COME_COOL: "カモン！",
}
## 挑発3種の色を分けないのは意図的。吹き出しとミニマップのリングが型ごとに変わると、
## 味方が読み取りたい「誰が呼んでいるか」に型のノイズが乗る
const EMOTE_COLOR := {
	Emote.NICE: Color(0.45, 1.0, 0.65),
	Emote.COME: Color(1.0, 0.85, 0.3),
	Emote.COME_HIP: Color(1.0, 0.85, 0.3),
	Emote.COME_COOL: Color(1.0, 0.85, 0.3),
}

## --- 挑発の型 -----------------------------------------------------------
## ラウンド中の「カモン！」は挑発モーションで、1 / 2 / 3 で型を選ぶ。
## 選んだ型はローカルな好みなので**同期しない**。出した瞬間に sync_emote へ乗るので
## それだけで全ピアに伝わる。名前は HUD の操作ヒントが引く
const TAUNT_STYLES := [Emote.COME, Emote.COME_HIP, Emote.COME_COOL]
const TAUNT_NAME := {
	Emote.COME: "前のめり",
	Emote.COME_HIP: "腰ふり",
	Emote.COME_COOL: "余裕",
}

## 頭上の役割ラベルの文字色。着せ替えで体の配色が変わるので、役割は体色ではなく
## ここで示す。ただし 48m の視認距離では文字は読めなくなるため、**文字色そのものを
## 役割色にして**近くでは文字が、遠くでは色の点が役割を伝えるようにしてある
const COLOR_WAITING := Color(0.62, 0.66, 0.72)
const COLOR_RUNNER := Color(0.2, 1.0, 0.45)
const COLOR_HUNTER := Color(1.0, 0.18, 0.22)
const ROLE_TEXT := {"runner": "にげ", "hunter": "おに", "ghost": "ゆうれい"}
## Reverse Tag の幽霊の文字色。役割色（緑・赤）と取り違えない白っぽい水色
const COLOR_GHOST := Color(0.75, 0.88, 1.0)

## --- リモートピアの補間 -------------------------------------------------
## インターネット越しでは到着間隔がばらつくので、同期値を直接 position に入れると
## その揺らぎがそのまま見える。exp 減衰なのでフレームレートには依存しない。
## 25 は MultiplayerSynchronizer の replication_interval(0.05) と釣り合う値
## （定常的な遅れ ≒ 速度/25 ≒ 同期1回分の移動量）。上げるほど追従が速く、荒くなる
const NET_SMOOTH := 25.0
## これ以上離れていたら補間せず飛ばす。teleport・マンホールワープ・落下復帰で
## 画面を横切って滑っていくのを防ぐ
const NET_SNAP_DIST := 5.0

var stamina := STAMINA_MAX
var exhausted := false
var is_dashing := false
var buffs := BuffSet.new()
var carry_velocity := Vector3.ZERO  # 動く床から毎フレーム渡される搬送速度
var bumper_bounce_velocity := Vector3.ZERO
var bumper_bounce_left := 0.0
var slide_ride := SlideRide.new()
## 滞空から起き上がりまでの全体。見た目の前傾に使うのでレプリケートする
var diving := false
var dive_recover := 0.0
var dive_cooldown := 0.0
var _slide_dive_recover_pending := false
## ダイブ開始時の世界座標Y角。カメラ操作でPlayer本体が回っても変えない。
var _dive_world_yaw := 0.0
var warp_lock := 0.0                # マンホールの往復ワープ防止
var warp_grace := 0.0               # ワープ直後、is_on_floor() の古い値を無視する猶予
var item: int = Item.NONE
## Reverse Tag の幽霊がバナナを再び持てるまでの秒
var _ghost_reload := 0.0
## 手持ちのバナナが幽霊として補充されたものか。幽霊でなくなったら手放すため
var _ghost_banana := false
var item_lock := 0.0                # >0 の間はルーレット中で、まだ使えない
var stun_left := 0.0                # バナナを踏んだ時の操作不能時間
## 転んでいる最中か。見た目の Slip モーションに使うのでレプリケートする
## （stun_left は権威ピアしか持っていないので、そのままでは他ピアで棒立ちになる）
var stunned := false
var emote_left := 0.0               # 権威ピアのみ。0 になったら sync_emote を戻す
var emote_cooldown := 0.0           # 権威ピアのみ
var taunt_style: int = Emote.COME   # 自分の端末だけの好み。同期しない（hud.gd が読む）

## 壁の角に押し付けられて動けなくなった時の検知・脱出用。
## cpu_hunter.gd / cpu_runner.gd と同じ stuck_escape.gd を共有する
var _stuck_timer := 0.0
var _stuck_from := Vector3.ZERO
var _stuck_kick := Vector3.ZERO
var _stuck_kick_left := 0.0

## MultiplayerSynchronizer が配る位置と向き。権威が毎物理フレーム書き、
## 他ピアは position / rotation.y をここへ補間する。
## ボディごと補間するので、視界判定とタッチ判定（どちらもボディ基準）と
## 見た目がずれない。向きはヨーだけ: ボディの x/z 回転は誰も触らないし、
## Euler をそのまま lerp すると ±PI をまたぐ瞬間に一回転する
@export var sync_position := Vector3.ZERO
@export var sync_yaw := 0.0
## カメラ基準の移動入力から求めた、Humanoid のローカルY回転。
## Player本体の向きとは分けて同期し、相手からも横走り・手前走りを再現する。
@export var sync_facing_yaw := 0.0
## 歩行モーション用の水平速度と滞空。権威ピアが実測して配る。
##
## 受け取る側で「同期位置が前回からどれだけ動いたか」から割り出してはいけない。
## それは移動時間ではなく**パケットの到着間隔**を測っていることになり、
## インターネット越し（トンネル経由の Web クライアント）だと到着が
## まとまったり途切れたりするだけで速度が乱高下し、脚が止まったり痙攣したりする。
## 速度は権威ピアだけが正確に知っているので、素直に配るのが一番確実で安い
@export var sync_speed := 0.0
@export var sync_air := false
## 味方ハンターの頭上ラベルに使うニックネーム。権威ピアが ProfileManager.player_name から書く
## (profile_updated を購読して追従するので、ラウンド中の変更も反映される)
@export var sync_nickname := ""
## 出しているエモート（Emote の値）。0 = 出していない。
## 終わるたび必ず 0 を挟むので、同じエモートを繰り返しても ON_CHANGE の同期が発火する
@export var sync_emote: int = Emote.NONE
@export var sync_slide := Vector4.ZERO
@export var sync_respawn_left := 0.0

var _current_color := Color.TRANSPARENT
var _camera_block_rids := {}

@onready var spring_arm: SpringArm3D = $SpringArm3D
@onready var camera: Camera3D = $SpringArm3D/Camera3D
@onready var humanoid: Node3D = $Humanoid
@onready var name_label: Label3D = $NameLabel
@onready var role_label: Label3D = $RoleLabel
@onready var emote_label: Label3D = $EmoteLabel
@onready var _emote_label_y: float = emote_label.position.y


func _enter_tree() -> void:
	# ノード名 = peer_id。生成時（ホスト側/レプリケート側とも）に権威を設定する
	set_multiplayer_authority(String(name).to_int())


func _ready() -> void:
	add_to_group("players")
	# L-09: 頭上の名札はプレイヤー名(利用者の入力)なので自動翻訳させない
	name_label.auto_translate_mode = Node.AUTO_TRANSLATE_MODE_DISABLED
	$TagArea.body_entered.connect(_on_tag_area_body_entered)
	if is_multiplayer_authority():
		sync_position = position
		sync_yaw = rotation.y
		sync_nickname = ProfileManager.player_name
		ProfileManager.profile_updated.connect(_on_profile_updated_for_nickname)
		camera.current = true
		spring_arm.add_excluded_object(get_rid())
		# ④自分のキャラ・コスチュームを反映する。他ピア分は GameManager.peer_profiles の
		# 同期（RPC）で受け取ってから反映するため、ここでは自分の分のみ
		humanoid.set_skin(ProfileManager.skin)
		humanoid.apply_costume(ProfileManager.costume_id, ProfileManager.costume_colors)
		humanoid.apply_hat(ProfileManager.hat_id)
	else:
		# スポーン時の同期値へ即座に合わせる。補間に任せると原点から滑って来る
		position = sync_position
		rotation.y = sync_yaw
		# ②④ 相手のコスチュームは GameManager.peer_profiles の同期を待って反映する。
		# 既に届いている場合に備えて即座にも試す（順序はどちらが先でも良い）
		GameManager.profiles_changed.connect(_apply_peer_costume)
		_apply_peer_costume()


## 接触判定はホストが一元的に行う（全ピアで発火するので必ずサーバ判定を挟む）
func _on_tag_area_body_entered(body: Node3D) -> void:
	if multiplayer.is_server():
		GameManager.report_touch(self, body)


func _process(delta: float) -> void:
	if delta <= 0.0:
		return
	if not is_multiplayer_authority():
		_follow_sync(delta)
	else:
		_update_placed_block_camera()
	humanoid.set_diving(diving)
	humanoid.set_stunned(stunned)
	humanoid.set_respawn(sync_respawn_left)
	humanoid.set_emote(sync_emote)
	humanoid.set_ghost(GameManager.is_ghost(self))
	# ダイブ中は開始時の見た目の向きを固定する。従来の 0.0 へ戻す処理では、
	# 横や手前を向いていてもカメラ奥へ向き直って見えていた。
	if diving and is_multiplayer_authority():
		sync_facing_yaw = wrapf(_dive_world_yaw - global_rotation.y, -PI, PI)
	var facing_yaw := 0.0 if stunned or sync_respawn_left > 0.0 else sync_facing_yaw
	if diving:
		# カメラを急回転した1フレームだけ姿勢が追従することも避ける。
		humanoid.rotation.y = facing_yaw
	humanoid.set_slide(sync_slide, global_rotation.y, delta, facing_yaw, FACING_TURN_SPEED)
	humanoid.update_motion(sync_speed, not sync_air, delta)
	# ダイブ中は前へ倒れ込む。diving はレプリケートされるので他ピアからも見える
	if diving or stunned or int(sync_slide.x) == SlideRide.Phase.NONE:
		humanoid.rotation.x = lerpf(humanoid.rotation.x,
			DIVE_PITCH if diving else 0.0, minf(delta * 12.0, 1.0))


## 非権威ピアのみ。同期された位置・向きへ滑らかに寄せる。
## 遠ければ補間せず飛ばす（ワープやラウンド開始のテレポート）
func _follow_sync(delta: float) -> void:
	if position.distance_squared_to(sync_position) > NET_SNAP_DIST * NET_SNAP_DIST:
		position = sync_position
		rotation.y = sync_yaw
		return
	var w := 1.0 - exp(-delta * NET_SMOOTH)
	position = position.lerp(sync_position, w)
	rotation.y = lerp_angle(rotation.y, sync_yaw, w)


func _unhandled_input(event: InputEvent) -> void:
	if not is_multiplayer_authority():
		return
	if event is InputEventMouseButton and event.pressed:
		# ブラウザのポインタロックはユーザー操作起点が必須のため、クリックで取得する
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	# Esc でのマウス解放は QuitMenu が開くときに行う
	elif event is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		apply_look_delta(event.relative)


func _physics_process(delta: float) -> void:
	_update_role_visuals()
	_update_name_label()
	_update_emote_label()
	if not is_multiplayer_authority():
		return

	_update_debug_item_shortcuts()
	# エモートは frozen の判定より前。凍っている鬼も、転んでいる最中も出せる。
	# dive / use_item と同じく _unhandled_input ではなくここで拾うのは、
	# 「押しっぱなしの間だけ有効」ではないものを物理フレームの粒度で揃えるため
	_tick_emote(delta)
	_tick_taunt_style()
	if Input.is_action_just_pressed("emote"):
		_start_emote()
	sync_respawn_left = maxf(0.0, sync_respawn_left - delta)
	buffs.tick(delta)
	warp_lock = maxf(warp_lock - delta, 0.0)
	stun_left = maxf(stun_left - delta, 0.0)
	# 終わるたび必ず false を挟むので、続けて2回転んでも ON_CHANGE の同期が発火する
	stunned = stun_left > 0.0
	dive_cooldown = maxf(dive_cooldown - delta, 0.0)
	item_lock = maxf(item_lock - delta, 0.0)
	_tick_dive(delta)

	var my_id := String(name).to_int()
	# 他キャラの頭の上は床として扱わない。ここを接地扱いすると重力が止まり、
	# 相手に乗ったまま空中で静止して落ちてこなくなる（横の押し出しで滑り落とす）
	var grounded := is_on_floor() and not CharacterSeparation.on_character(self)
	# 結果表示中・ヘッドスタート中の鬼・バナナで転倒中・ダイブ中は移動不可
	# （カメラ操作は可能）。ダイブは踏み切った後に軌道を変えられない＝空振りしうる
	var frozen := (GameManager.state == GameManager.State.RESULT
		or stun_left > 0.0 or sync_respawn_left > 0.0 or diving)
	# 静止するのは「今の鬼」。Reverse Tag では入れ替え直後の新しい鬼も同じ扱いになる
	if (GameManager.state == GameManager.State.PLAYING
			and GameManager.is_hunter_node(self)
			and GameManager.head_start_left > 0.0):
		frozen = true
	_tick_ghost_banana(delta)
	if (not frozen or GameManager.debug_cpu_runner) \
			and Input.is_action_just_pressed("use_item"):
		_use_item()

	if warp_grace > 0.0 or not grounded:
		velocity += get_gravity() * delta
	# 斜面下端の逆走アプローチ中は is_on_floor() が一時的に false でも
	# 実際に滑り台と接触中なので、ダイブの踏み切りを許可する。
	if (warp_grace <= 0.0 and (grounded or slide_ride.approaching_reverse())
			and not frozen and not slide_ride.active()
			and dive_cooldown <= 0.0 and Input.is_action_just_pressed("dive")):
		_start_dive()

	var input_dir := Vector2.ZERO
	if not frozen:
		input_dir = Input.get_vector("move_left", "move_right", "move_forward", "move_back")
	if input_dir != Vector2.ZERO:
		# -Z がモデルの正面。Player本体はカメラの基準なので回さず、
		# Humanoid のローカル角だけを更新する。
		sync_facing_yaw = atan2(-input_dir.x, -input_dir.y)
	var direction := (transform.basis * Vector3(input_dir.x, 0.0, input_dir.y)).normalized()
	slide_ride.tick(delta)

	_update_stuck(delta, direction, grounded, frozen)
	_update_stamina(delta, direction != Vector3.ZERO, frozen)
	var holding_bumper_bounce := bumper_bounce_left > 0.0
	bumper_bounce_left = maxf(bumper_bounce_left - delta, 0.0)

	var speed := BASE_SPEED * GameManager.speed_mult_of(self) * buffs.get_mult(&"speed")
	if is_dashing:
		speed *= DASH_MULT

	# 接地中は即座に目標速度へ。空中では慣性を保ったまま弱く操作する。
	# ジャンプ台やブーストで得た初速が次フレームで消えないようにするため、
	# 空中で入力が無い場合は水平速度に一切手を加えない。
	var target := Vector2(direction.x, direction.z) * speed
	if sync_respawn_left > 0.0:
		velocity.x = 0.0
		velocity.z = 0.0
	elif holding_bumper_bounce:
		velocity.x = bumper_bounce_velocity.x
		velocity.z = bumper_bounce_velocity.z
	elif slide_ride.active():
		velocity = slide_ride.move(velocity, delta, direction, SLIDE_STEER, SLIDE_MIN_SPEED)
		velocity = _assist_slide_block_escape(velocity, direction)
		floor_snap_length = SLIDE_SNAP
	elif slide_ride.phase == SlideRide.Phase.RECOVER and grounded:
		velocity = slide_ride.recover_motion(velocity, target, delta)
		floor_snap_length = 0.1
	elif warp_grace > 0.0:
		warp_grace = maxf(warp_grace - delta, 0.0)
		if direction != Vector3.ZERO:
			velocity.x = move_toward(velocity.x, target.x, AIR_ACCEL * delta)
			velocity.z = move_toward(velocity.z, target.y, AIR_ACCEL * delta)
	elif stun_left > 0.0 and grounded:
		# 転倒中は入力が無いので、通常の接地処理だと目標速度ゼロで即座に止まる。
		# 摩擦だけで落として「足をすくわれて尻で滑る」勢いを残す
		floor_snap_length = 0.1
		var slip := Vector2(velocity.x, velocity.z).move_toward(Vector2.ZERO, SLIP_DRAG * delta)
		velocity.x = slip.x
		velocity.z = slip.y
	elif grounded:
		floor_snap_length = 0.1
		var hv := Vector2(velocity.x, velocity.z)
		if hv.length() > speed + 0.5:
			# 通常速度を超えている間は目標速度で上書きせず、摩擦で落とす。
			# ここが無いと滑り台の出口やブーストの勢いが着地の1フレームで消える
			var keep := hv.normalized() * maxf(hv.length() - GROUND_DRAG * delta, speed)
			if target != Vector2.ZERO:
				keep = keep.lerp(target.normalized() * keep.length(),
					minf(STEER_WHILE_FAST * delta, 1.0))
			velocity.x = keep.x
			velocity.z = keep.y
		else:
			velocity.x = target.x
			velocity.z = target.y
	elif direction != Vector3.ZERO:
		velocity.x = move_toward(velocity.x, target.x, AIR_ACCEL * delta)
		velocity.z = move_toward(velocity.z, target.y, AIR_ACCEL * delta)

	# 重なりをほどく速度は carry_velocity と同じく一時的に足すだけにする。
	# velocity に残すと毎フレーム蓄積して吹き飛ぶ
	var separate := CharacterSeparation.push(self)
	velocity += carry_velocity + separate
	move_and_slide()
	velocity -= carry_velocity + separate
	carry_velocity = Vector3.ZERO

	# 歩行モーションは物理の実測値で駆動する。_process 側で位置差分を取ると、
	# 描画が物理より速いフレームで差分が 0 になり Idle と Run がばたつく
	sync_speed = Vector2(velocity.x, velocity.z).length()
	sync_air = not grounded
	sync_slide = slide_ride.visual()

	if global_position.y < WorldData.FALL_LIMIT:
		respawn_after_fall()

	# 移動が確定した後に配る。position を直接同期していないので、ここを消すと
	# 他ピアからこのプレイヤーが完全に静止して見える
	sync_position = position
	sync_yaw = rotation.y


## ダイブは「滞空 -> 着地 -> 起き上がり」の3段階。
## diving は最後まで true のままにして、見た目の前傾を起き上がりまで続ける
func _tick_dive(delta: float) -> void:
	if not diving:
		return
	# 滑り台上ではダイブを解除せず、出口へ出てから起き上がりを始める。
	if slide_ride.sliding_dive():
		dive_recover = 0.0
		return
	if dive_recover > 0.0:
		dive_recover = maxf(dive_recover - delta, 0.0)
		if dive_recover <= 0.0:
			diving = false
	elif is_on_floor():
		dive_recover = DIVE_SLIDE_RECOVER if _slide_dive_recover_pending else DIVE_RECOVER
		_slide_dive_recover_pending = false


## 前方へ低く飛び込む。踏み切った後は操作できない（frozen 扱い）ので、
## 着地までの軌道が読まれると空振りする
func _start_dive() -> void:
	# Player本体はカメラ基準で固定されるため、その正面ではなく、画面上で
	# 実際に向いている Humanoid の正面をダイブ方向として固定する。
	sync_facing_yaw = humanoid.rotation.y
	var fwd := -humanoid.global_transform.basis.z
	fwd.y = 0.0
	fwd = fwd.normalized()
	_dive_world_yaw = atan2(-fwd.x, -fwd.z)
	sync_facing_yaw = wrapf(_dive_world_yaw - global_rotation.y, -PI, PI)
	velocity = fwd * DIVE_SPEED
	velocity.y = DIVE_UP
	diving = true
	dive_recover = 0.0
	dive_cooldown = DIVE_COOLDOWN
	_slide_dive_recover_pending = false
	if slide_ride.begin_dive_from_approach(velocity):
		# 斜面との接触は維持し、水平の飛び込み速度だけを滑走へ渡す。
		velocity.y = 0.0


## --- エモート -----------------------------------------------------------

## F キー。文言は状況で決まるので選ぶ操作は無い。
## 出している最中とクールダウン中は受け付けない
func _start_emote() -> void:
	if emote_left > 0.0 or emote_cooldown > 0.0:
		return
	sync_emote = _emote_for_state()
	emote_left = EMOTE_TIME
	emote_cooldown = EMOTE_COOLDOWN


## 1 / 2 / 3 で挑発の型を選ぶ。出している最中でもクールダウン中でも切り替えられる
## （次に出すときに効く）。押しっぱなしは意味が無いので just_pressed で拾う
func _tick_taunt_style() -> void:
	for i in TAUNT_STYLES.size():
		if Input.is_action_just_pressed("taunt_%d" % (i + 1)):
			taunt_style = TAUNT_STYLES[i]
			return


## ラウンド中は仲間を呼ぶ「カモン」（選んだ挑発の型）、
## それ以外（待機中・リザルト）は「ナイス」
func _emote_for_state() -> int:
	return taunt_style if GameManager.state == GameManager.State.PLAYING else Emote.NICE


func _tick_emote(delta: float) -> void:
	emote_cooldown = maxf(emote_cooldown - delta, 0.0)
	if emote_left <= 0.0:
		return
	emote_left = maxf(emote_left - delta, 0.0)
	if emote_left <= 0.0:
		sync_emote = Emote.NONE


## 頭上の吹き出し（全ピアで実行）。
##
## ラウンド中は**見る側と出す側が同じ側のときだけ**表示する。
## ここを緩めると逃走者のエモートが鬼の画面に出て、視認していないのに位置が割れる。
## 待機中とリザルト中はまだ／もう陣営が無いので全員に見せる
func _update_emote_label() -> void:
	if sync_emote == Emote.NONE:
		emote_label.visible = false
		return
	var visible_to_me := true
	if GameManager.state == GameManager.State.PLAYING and GameManager.team.enabled:
		# Reverse Tag は「同じ側」= 同じチーム
		visible_to_me = GameManager.team.team_of_name(String(name)) == GameManager.team.my_team()
	elif GameManager.state == GameManager.State.PLAYING:
		var my_id := String(name).to_int()
		var local_id := multiplayer.get_unique_id()
		visible_to_me = (my_id != GameManager.runner_id) == (local_id != GameManager.runner_id)
	emote_label.visible = visible_to_me
	if not visible_to_me:
		return
	emote_label.position.y = EMOTE_LABEL_Y_SELF if is_multiplayer_authority() else _emote_label_y
	emote_label.text = tr(EMOTE_TEXT[sync_emote])
	emote_label.modulate = EMOTE_COLOR[sync_emote]


## 壁の角に押し付けられて move_and_slide() が動けなくなった時の脱出。
## 移動しようとしている(direction != ZERO)のにほとんど動けていない状態を検知し、
## 直前の衝突法線から離れる向きへ一時的にキックする。cpu_hunter.gd の
## _avoid_stuck と同じ判断だが、逃走者にはナビ目標が無いので入力方向で見る
func _update_stuck(delta: float, direction: Vector3, grounded: bool, frozen: bool) -> void:
	if _stuck_kick_left > 0.0:
		add_carry(_stuck_kick)
		_stuck_kick_left -= delta
	if frozen or not grounded or direction == Vector3.ZERO \
			or slide_ride.active() or warp_grace > 0.0:
		_stuck_timer = 0.0
		_stuck_from = global_position
		return
	_stuck_timer += delta
	if _stuck_timer < STUCK_ESCAPE.STUCK_TIME:
		return
	var moved := Vector2(global_position.x - _stuck_from.x,
		global_position.z - _stuck_from.z).length()
	_stuck_timer = 0.0
	_stuck_from = global_position
	if moved >= STUCK_ESCAPE.STUCK_DIST:
		return
	var kick := STUCK_ESCAPE.normal_kick(self, BASE_SPEED)
	if kick != Vector3.ZERO:
		_stuck_kick = kick
		_stuck_kick_left = STUCK_ESCAPE.KICK_TIME


## 滑走中の汎用スタック脱出は、斜面を逆走させたり手すりの外へ押し出すため使わない。
## 代わりに設置ブロックとの接触が残っている間だけ、滑り台を横切る入力へ
## 最低速度を与える。左右を選ぶのはプレイヤーで、自動回避は行わない。
func _assist_slide_block_escape(v: Vector3, input_direction: Vector3) -> Vector3:
	var touching_block: Node = null
	for i in get_slide_collision_count():
		var collider := get_slide_collision(i).get_collider() as Node
		if collider != null and collider.is_in_group("placed_blocks"):
			touching_block = collider
			break
	if touching_block == null:
		return v
	# 左右入力が無い場合も「挟まって接触中」を検知し、最初の接触から
	# 5秒以内にサーバが通常と同じフェードで消す。
	if touching_block.has_method("report_slide_collision"):
		touching_block.report_slide_collision()
	if input_direction == Vector3.ZERO:
		return v
	var side := Vector3.UP.cross(slide_ride.direction).normalized()
	var side_input := input_direction.dot(side)
	if absf(side_input) < 0.1:
		return v
	var target_side := signf(side_input) * SLIDE_BLOCK_SIDE_SPEED
	var current_side := v.dot(side)
	if current_side * signf(target_side) >= SLIDE_BLOCK_SIDE_SPEED:
		return v
	return v + side * (target_side - current_side)


func _update_stamina(delta: float, moving: bool, frozen: bool) -> void:
	var stamina_max := GameManager.stamina_max_for(String(name).to_int())
	var wants_dash := Input.is_action_pressed("dash") and moving and not frozen
	is_dashing = wants_dash and not exhausted and stamina > 0.0
	if is_dashing:
		stamina = maxf(stamina - STAMINA_DRAIN * delta, 0.0)
		if stamina <= 0.0:
			exhausted = true
			is_dashing = false
	else:
		stamina = minf(stamina + STAMINA_REGEN * delta, stamina_max)
		if exhausted and stamina >= STAMINA_RECOVER:
			exhausted = false


func stamina_max() -> float:
	return GameManager.stamina_max_for(String(name).to_int())


## ラウンド開始時に GameManager（RPC 内）から呼ばれる。権威ピア上でのみ有効。
func teleport(pos: Vector3) -> void:
	if not is_multiplayer_authority():
		return
	sync_respawn_left = 0.0
	global_position = pos
	sync_position = position  # 他ピアが次の物理フレームを待たずスナップできるように
	velocity = Vector3.ZERO
	bumper_bounce_left = 0.0
	stamina = stamina_max()
	exhausted = false
	buffs.clear()
	warp_lock = 0.0
	warp_grace = 0.0
	slide_ride.reset()
	sync_slide = Vector4.ZERO
	diving = false
	dive_recover = 0.0
	dive_cooldown = 0.0
	_slide_dive_recover_pending = false
	_dive_world_yaw = 0.0
	stun_left = 0.0
	stunned = false
	item = Item.NONE
	item_lock = 0.0
	item_changed.emit(item)
	sync_emote = Emote.NONE  # ラウンドをまたいで吹き出しを残さない
	emote_left = 0.0
	emote_cooldown = 0.0
	_stuck_from = global_position
	_stuck_kick_left = 0.0


## ホスト引き継ぎ後のラウンド再開で、切断前の自分の状態へ戻す。権威ピア上でのみ有効。
## teleport() はスタミナ・アイテム等を全部リセットするので、その後に上書きする。
## 向きは HostMigration.snapshot_for_resume() が読む rotation.y(ボディのヨー)と対で、
## 他ピアへは sync_yaw で配られる。ダイブ中の見た目などの一時状態は戻さない
func restore_after_migration(pos: Vector3, yaw: float, stamina_value: float, item_id: int) -> void:
	if not is_multiplayer_authority():
		return
	teleport(pos)
	rotation.y = yaw
	sync_yaw = yaw
	stamina = minf(stamina_value, stamina_max())
	item = item_id
	item_lock = 0.0
	item_changed.emit(item)


## --- 持ち物アイテム -----------------------------------------------------

func _update_debug_item_shortcuts() -> void:
	if not GameManager.debug_cpu_runner:
		return
	if Input.is_action_just_pressed("debug_return_main"):
		NetworkManager.leave.call_deferred()
	elif Input.is_action_just_pressed("debug_give_banana"):
		give_debug_item(Item.BANANA)
	elif Input.is_action_just_pressed("debug_give_block"):
		give_debug_item(Item.BLOCK)
	elif Input.is_action_just_pressed("debug_give_rocket"):
		give_debug_item(Item.ROCKET)


## CPU逃走者デバッグ専用。ルーレットを通さず、Eですぐ使える状態にする。
func give_debug_item(id: int) -> void:
	if not is_multiplayer_authority() or not GameManager.debug_cpu_runner:
		return
	if id not in [Item.ROCKET, Item.BANANA, Item.BLOCK]:
		return
	item = id
	item_lock = 0.0
	item_changed.emit(item)

## ？ブロックから受け取る。1個だけ持てるので、新しく取ると上書きされる。
## 中身は ITEM_ROULETTE 秒かけて確定する演出にするため、その間は使用も止める
## （見た目だけ回して裏では即使える、という食い違いを作らない）
func give_item(id: int) -> void:
	if not is_multiplayer_authority():
		return
	item = id
	item_lock = ITEM_ROULETTE
	item_changed.emit(item)


## 幽霊はバナナを持ち続ける（使ったら GHOST_BANANA_COOLDOWN 後にまた持つ）。
## ？ブロックは幽霊を相手にしないので、これが幽霊の唯一の手段になる
func _tick_ghost_banana(delta: float) -> void:
	if not GameManager.is_ghost(self):
		_ghost_reload = 0.0
		# 幽霊のバナナは幽霊の間だけのもの。持ったまま復活・入れ替えになると、
		# 逃げ役や鬼になってから使い放題の1本をもう1本得してしまう（KAN-107）
		if _ghost_banana:
			_ghost_banana = false
			if item == Item.BANANA:
				item = Item.NONE
				item_lock = 0.0
				item_changed.emit(item)
		return
	_ghost_reload = maxf(_ghost_reload - delta, 0.0)
	if _ghost_reload <= 0.0 and item != Item.BANANA:
		item = Item.BANANA
		item_lock = 0.0
		_ghost_banana = true
		item_changed.emit(item)


func _use_item() -> void:
	if item_lock > 0.0:
		return  # ルーレットが回りきるまでは中身が確定していない
	if item == Item.BANANA and GameManager.is_ghost(self):
		_ghost_reload = GameManager.team.GHOST_BANANA_COOLDOWN
	match item:
		Item.ROCKET:
			var fwd := -global_transform.basis.z
			launch(Vector3(fwd.x, 0.0, fwd.z).normalized() * ROCKET_FORWARD
				+ Vector3(0, ROCKET_UP, 0))
		Item.BANANA:
			if _is_hunter_for_items():
				var fwd := -global_transform.basis.z
				fwd = Vector3(fwd.x, 0.0, fwd.z).normalized()
				_request_drop(Item.BANANA,
					global_position + fwd * BANANA_THROW_SPAWN + Vector3.UP,
					fwd * BANANA_THROW_FORWARD + Vector3.UP * BANANA_THROW_UP
						+ velocity * BANANA_CARRY_RATIO)
			else:
				var back := global_transform.basis.z
				_request_drop(Item.BANANA,
					global_position + Vector3(back.x, 0.0, back.z).normalized() * BANANA_BEHIND)
		Item.BLOCK:
			var back := global_transform.basis.z
			_request_drop(Item.BLOCK,
				global_position + Vector3(back.x, 0.0, back.z).normalized() * BLOCK_BEHIND)
		_:
			return
	item = Item.NONE
	_ghost_banana = false
	item_changed.emit(item)


## 置き物の生成はサーバに一任する。クライアントが自前で生成しても
## MultiplayerSpawner を通らず他ピアへ同期されないため。
## 自分がサーバなら rpc_id(1) のセルフ配信に頼らず直接呼ぶ
func _request_drop(kind: int, pos: Vector3, launch_velocity := Vector3.ZERO) -> void:
	if multiplayer.is_server():
		GameManager.request_drop(kind, pos, rotation.y, launch_velocity)
	else:
		GameManager.request_drop.rpc_id(1, kind, pos, rotation.y, launch_velocity)


func _is_hunter_for_items() -> bool:
	# 幽霊は前へ投げて鬼に当てるのが仕事。Reverse Tag の鬼・逃げは旧モードと同じ扱い
	if GameManager.in_team_round():
		return GameManager.is_ghost(self) or GameManager.is_hunter_node(self)
	var my_id := String(name).to_int()
	if GameManager.state == GameManager.State.WAITING:
		return my_id != GameManager.wanted_runner
	return my_id != GameManager.runner_id


## 置き壁は通行と視線判定には残し、ローカルの三人称カメラだけ通過させる。
## 壁自身がカメラと注視点の間にあるかを判定し、必要な間だけ半透明にする。
func _update_placed_block_camera() -> void:
	var live := {}
	for node in get_tree().get_nodes_in_group("placed_blocks"):
		if not node is CollisionObject3D:
			continue
		var block := node as CollisionObject3D
		var id := block.get_instance_id()
		live[id] = true
		register_placed_block_camera(block)

	for id in _camera_block_rids.keys():
		if not live.has(id):
			spring_arm.remove_excluded_object(_camera_block_rids[id])
			_camera_block_rids.erase(id)


func register_placed_block_camera(block: CollisionObject3D) -> void:
	if not is_multiplayer_authority():
		return
	var id := block.get_instance_id()
	if not _camera_block_rids.has(id):
		var rid := block.get_rid()
		spring_arm.add_excluded_object(rid)
		_camera_block_rids[id] = rid
	if block.has_method("update_camera_obscured"):
		# Camera3D の位置は SpringArm の内部更新より前だと前フレームの値になる。
		# アームの向きから本来の4m位置を直接作り、更新順に依存させない。
		var target := spring_arm.global_position
		var desired_camera := target \
			+ spring_arm.global_transform.basis.z.normalized() * spring_arm.spring_length
		block.update_camera_obscured(target, desired_camera)


## --- ギミックから呼ばれる API ------------------------------------------
## いずれも「そのボディの権威ピア」でのみ適用する。
## 移動結果は既存の位置レプリケーションで他ピアへ伝わるため RPC は不要。

## マウス/タッチドラッグ共通の視点操作。sensitivity 省略時は現在の設定値を使う
## (タッチ側(touch_look_zone.gd)は既定引数のまま呼び、マウス側(_unhandled_input)も同様)。
func apply_look_delta(delta: Vector2, sensitivity := SettingsManager.mouse_sensitivity) -> void:
	if not is_multiplayer_authority():
		return
	rotate_y(-delta.x * sensitivity)
	spring_arm.rotation.x = clampf(
		spring_arm.rotation.x - delta.y * sensitivity,
		deg_to_rad(PITCH_MIN), deg_to_rad(PITCH_MAX))


## ジャンプ台などの打ち上げ。y は上書き、水平は加算
func launch(v: Vector3) -> void:
	if not is_multiplayer_authority():
		return
	slide_ride.reset()
	sync_slide = Vector4.ZERO
	if v.y != 0.0:
		velocity.y = v.y
	velocity.x += v.x
	velocity.z += v.z
	_stuck_from = global_position
	_stuck_kick_left = 0.0


## バンパー反動の間だけ、ダッシュ・ブースト由来の目標速度で押し戻されないようにする。
## 視点操作や上方向の物理は止めず、操作不能状態は作らない。
func hold_bumper_bounce(horizontal: Vector3, duration: float) -> void:
	if not is_multiplayer_authority():
		return
	bumper_bounce_velocity = horizontal
	bumper_bounce_left = duration


## マンホールのワープ。着地先で即座に再ワープしないよう warp_lock を張る。
## exit_kick は水平方向の勢い（manhole.gd 側で「進行方向」から作る）。
## これが無いと無操作時に真上へ飛んで同じ場所へ落ち、フタへ戻って再突入する
func warp_to(pos: Vector3, up_vel: float, exit_kick := Vector3.ZERO) -> void:
	if not is_multiplayer_authority():
		return
	global_position = pos
	velocity = Vector3(exit_kick.x, up_vel, exit_kick.z)
	bumper_bounce_left = 0.0
	warp_lock = 0.9
	warp_grace = WARP_GRACE
	slide_ride.reset()
	sync_slide = Vector4.ZERO
	_stuck_from = global_position
	_stuck_kick_left = 0.0
	effect_gained.emit(Effect.WARP)


func apply_boost(mult: float, dur: float, kick: Vector3) -> void:
	if not is_multiplayer_authority():
		return
	buffs.add(&"speed", mult, dur)
	velocity.x += kick.x
	velocity.z += kick.z
	effect_gained.emit(Effect.BOOST)


## 動く床・回転床が毎フレーム乗客に渡す搬送速度
func add_carry(v: Vector3) -> void:
	carry_velocity += v


## 滑り台が毎フレーム呼ぶ。呼ばれている間だけ滑走状態になり、
## 接地していても通常の移動制御（目標速度への上書き）を止める。
## 権威チェックは add_carry() と同じく呼び出し側（Area）が行う
func apply_slide(dir: Vector3, accel: float, cap: float, pitch := 0.0,
		distance_from_bottom := INF, distance_from_top := INF, source_id := 0) -> void:
	if sync_respawn_left > 0.0 or stunned or warp_grace > 0.0 or bumper_bounce_left > 0.0:
		return
	# ダイブ中に滑り台へ入ったら、高さや進入方向に関係なく
	# diving と進入時の向きは維持し、水平速度だけを下向きにする。
	var dive_entry := diving
	if dive_entry:
		dive_recover = 0.0
		_slide_dive_recover_pending = false
		# 斜面へ接触した後も DIVE_UP を残すと Area から浮いて再進入する。
		# 飛び込みの水平勢いは SlideRide 側で残し、垂直上昇だけ止める。
		velocity.y = minf(velocity.y, 0.0)
	slide_ride.contact(source_id, dir, pitch, accel, cap, distance_from_bottom,
		distance_from_top, velocity, dive_entry)


func release_slide(source_id: int) -> void:
	var was_dive_sliding := slide_ride.sliding_dive()
	slide_ride.release(source_id)
	if was_dive_sliding and not slide_ride.sliding_dive():
		_slide_dive_recover_pending = true
	sync_slide = slide_ride.visual()


## バナナを踏んだ時の転倒
func apply_stun(seconds: float) -> void:
	slide_ride.reset()
	sync_slide = Vector4.ZERO
	if not is_multiplayer_authority():
		return
	stun_left = maxf(stun_left, seconds)
	stunned = true
	# 水平速度はここで殺さない。走っていた勢いのまま尻で滑らせる（SLIP_DRAG で減速する）
	effect_gained.emit(Effect.STUN)


## 役割の見た目（全ピアで実行）。
##
## 役割は頭上の文字ラベルで出す。名前ラベルと違い**逃走者にも鬼にも見せる**:
## 見えている相手の役割が分からないと成立しないゲームだからで、視界に入った時
## しか描画されない以上、位置情報の非対称（README）は崩れない。
## 自分の頭上には出さない（自分の役割は HUD が出している）。
func _update_role_visuals() -> void:
	if GameManager.in_team_round():
		_update_team_role_visuals()
		return
	var my_id := String(name).to_int()
	var waiting := GameManager.state == GameManager.State.WAITING
	var is_runner := my_id == (GameManager.wanted_runner if waiting else GameManager.runner_id)
	var color := COLOR_WAITING
	if is_runner:
		color = COLOR_RUNNER
	elif not waiting:
		color = COLOR_HUNTER
	role_label.visible = my_id != multiplayer.get_unique_id() and not (waiting and not is_runner)
	if color != _current_color:
		_current_color = color
		role_label.modulate = color
		# 準備中の立候補者は「逃げる役に立候補している」ことだけ示す
		role_label.text = tr(ROLE_TEXT["runner"] if is_runner else ROLE_TEXT["hunter"])


## Reverse Tag の頭上ラベル。役割（おに / にげ / ゆうれい）を役割色で出すのは旧モードと同じ。
## 自分の頭上には出さない（自分の役割は HUD が出している）
func _update_team_role_visuals() -> void:
	var key := "runner"
	var color := COLOR_RUNNER
	if GameManager.is_ghost(self):
		key = "ghost"
		color = COLOR_GHOST
	elif GameManager.is_hunter_node(self):
		key = "hunter"
		color = COLOR_HUNTER
	role_label.visible = String(name).to_int() != multiplayer.get_unique_id()
	if color != _current_color:
		_current_color = color
		role_label.modulate = color
		role_label.text = tr(ROLE_TEXT[key])


## ②④ 他ピア（自分以外）のキャラ・コスチュームを GameManager.peer_profiles から反映する
func _apply_peer_costume() -> void:
	var peer_id := String(name).to_int()
	if not GameManager.peer_profiles.has(peer_id):
		return
	var info: Dictionary = GameManager.peer_profiles[peer_id]
	var colors := ProfileManager.colors_from_html(info.get("colors", []))
	humanoid.set_skin(int(info.get("skin", 0)))
	humanoid.apply_costume(StringName(info.get("costume", "default")), colors)
	humanoid.apply_hat(StringName(info.get("hat", "none")))


## 着せ替え画面での名前変更をロビー待機中/対戦中でも即座に追従させる。
## sync_nickname は同期プロパティなので、書き込むだけで他ピアへも伝わる
func _on_profile_updated_for_nickname() -> void:
	sync_nickname = ProfileManager.player_name


## 頭上の名前ラベル。逃走者には見せない（味方ハンター同士にのみ表示する）。
## WAITING 中は runner_id が未確定(-1)なので、PLAYING に限定して誤表示を避ける
func _update_name_label() -> void:
	var my_id := String(name).to_int()
	var local_id := multiplayer.get_unique_id()
	if GameManager.in_team_round():
		# 名前は味方にだけ見せ、チームの色で塗る（誰が味方かを頭上で分かるようにする）
		var t := GameManager.team.team_of_name(String(name))
		name_label.visible = my_id != local_id and t >= 0 and t == GameManager.team.my_team()
		if t >= 0:
			name_label.modulate = GameManager.team.TEAM_COLORS[t]
		if not sync_nickname.is_empty() and name_label.text != sync_nickname:
			name_label.text = sync_nickname
		return
	name_label.modulate = Color.WHITE
	var playing := GameManager.state == GameManager.State.PLAYING
	var viewer_is_hunter := playing and local_id != GameManager.runner_id
	var target_is_hunter := playing and my_id != GameManager.runner_id
	name_label.visible = viewer_is_hunter and target_is_hunter and my_id != local_id
	if not sync_nickname.is_empty() and name_label.text != sync_nickname:
		name_label.text = sync_nickname


## 落下復帰専用。ラウンド開始などの通常teleportにはペナルティを付けない。
func respawn_after_fall() -> void:
	if not is_multiplayer_authority():
		return
	teleport(WorldData.respawn_point(self))
	stun_left = 0.0
	stunned = false
	sync_respawn_left = 3.0
