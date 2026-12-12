extends Node

## 鬼ごっこゲーム用 非対称 Elo レーティング計算およびランキング管理 Autoload。
## 1人 (Runner) vs 多人数 (Hunter) の非対称対戦に合わせたレート変動を算出する。

signal rating_changed(old_rating: int, new_rating: int, delta: int)
## C-03 R-4: サーバーが黙って補正したレートを、実際にユーザーへ知らせるべき瞬間にだけ発火する。
## 通常の試合終了時にも発火するrating_changedとは別に用意する(二重通知を防ぐため)。
## delta==0(見た目上変化なし)の場合は発火しない。試合中の即時補正
## (apply_server_rating_correction)と起動時reconciliation(_reconcile_server_rating)の
## 両方から発火しうる。
##
## **「クライアントとサーバーは同じElo計算式を使うので常に一致する」わけではない**
## (R-4時点のコメントはそう書いていたが誤り。C-03 R-11で実態に合わせて書き直した)。
## 一致するのは次の条件がそろったときだけで、それ以外は数Ptのズレが出る:
##  - 人数Nが一致すること。CPU鬼が枠を埋める試合は R-11 で cpu_hunter_count を
##    送るようにしたので揃う。
##  - 鬼側の楽観計算は下の calculate_rating_delta() が「味方の鬼は全員自分と同レート」
##    と仮定する(自分のレートをN個複製する)ため、**人間の鬼が2人以上いて、かつ
##    レートがばらついている試合では原理的に一致しない**。ここは意図的な簡略化で、
##    最終的にはサーバー確定値がこのシグナル経由で上書きする。
## つまり補正トーストは「例外的に出るもの」だが「絶対に出ないもの」ではない。
signal server_rating_corrected(old_rating: int, new_rating: int, delta: int)

## rating_report.gdと同じ理由(headless単体実行でclass_nameのグローバル登録が
## 更新されていないケースへの対処)でpreloadを使う
const _RatingBackendClientScript := preload("res://autoload/rating_backend_client.gd")

## H-03: 結果画面がレート内訳を表示するための退避場所（calculate_rating_delta() の
## 直近の呼び出し結果）。既存の戻り値(int)とそれに依存するテスト(tests/rating_model.gd)を
## 変えないため、戻り値をDictionary化せずここへ退避する方式にした。
## base + bonus は必ず total と一致する（個別にround()すると1Pt合わないことがあるため、
## bonus をroundしてから base = total - bonus で求めている）
var last_delta_breakdown := {"total": 0, "base": 0, "bonus": 0}

## KAN-81: rating-apiへ最後に送れた表示名。profile_updated は名前以外の変更でも発火するため、
## 変化が無いのに毎回送らないための記憶(eos_manager.gd の _last_synced_display_name と同じ目的)。
## 送信に失敗したときは更新しない(次の profile_updated か次回起動で再送する)
var _last_pushed_display_name: String = ""

## ⑦RankingManagerはEosManagerよりも先にautoload初期化されるため、ここで
## eos_initializedへ接続してもシグナルの発火を取りこぼす心配は無い(project.godotの
## [autoload]順で保証されている)
func _ready() -> void:
	EosManager.eos_initialized.connect(_on_eos_initialized)
	ProfileManager.profile_updated.connect(_push_display_name)


## ⑦EOS初期化成功時に起動時reconciliationを実行する。C-03 R-5で旧・切断ペナルティ
## 経路(friend-apiの/report-penalty・/consume-penalty)を廃止したため、以前ここにあった
## _consume_pending_penalty()は不要になった――対戦中の切断ペナルティはrating-apiの
## ratingsテーブルへ直接反映されるため、_reconcile_server_rating()の通常のサーバー照合が
## そのまま拾う
func _on_eos_initialized(success: bool) -> void:
	if not success:
		return
	_reconcile_server_rating()


## KAN-81: 公開ランキングに出す自分の表示名をrating-apiへ送る。サーバーは本人の既存の行にしか
## 書かない(行が無い=claim前は not_claimed で何もしない)ので、claim成功後と照合時に呼ぶ。
## 他の rating-api 呼び出しと同じゲート規約(USE_LIVE_RATING_BACKEND かつ EOS接続済み)
func _push_display_name() -> void:
	if not (BackendConfig.USE_LIVE_RATING_BACKEND and EosManager.is_eos_available):
		return
	var display_name := ProfileManager.player_name
	if display_name == _last_pushed_display_name:
		return
	var res := await _RatingBackendClientScript.set_display_name(self, display_name)
	if res.get("api_ok", false) and res.get("ok", false):
		_last_pushed_display_name = display_name


## C-03 R-4: 起動時、サーバー権威のレートとローカル値を同期する。USE_LIVE_RATING_BACKENDが
## falseの間、またはEOS未接続の間は既存の他ガード(rating_report.gd等)と同じ規約で
## 即return(現状ゼロ挙動変化)
func _reconcile_server_rating() -> void:
	if not (BackendConfig.USE_LIVE_RATING_BACKEND and EosManager.is_eos_available):
		return
	var res := await _RatingBackendClientScript.get_rating(self)
	if not res.get("api_ok", false) or not res.get("ok", false):
		return  # 通信エラー・rate_limited等。次回起動時に再試行するだけで諦める

	if not res.get("claimed", false):
		if ProfileManager.initial_rating_claimed:
			# サーバー側の行消失等の極めて稀な矛盾ケース。再claimするとサーバー側の
			# matches_played/winsをローカルratingだけの新規行で0から作り直してしまうため、
			# 安全側に倒して何もしない
			return
		var claim_res := await _RatingBackendClientScript.claim_initial_rating(self, ProfileManager.rating)
		if claim_res.get("api_ok", false) and claim_res.get("ok", false):
			ProfileManager.mark_initial_rating_claimed()
			_push_display_name()
		return  # 初回claimは「補正」ではないのでUI通知はしない(差分が無いため)

	_push_display_name()
	var old_r := ProfileManager.rating
	ProfileManager.apply_server_rating_snapshot(
		int(res.get("rating", old_r)), int(res.get("highest_rating", ProfileManager.highest_rating)))
	var new_r := ProfileManager.rating
	if new_r != old_r:
		EosManager.upload_rating(new_r)
		rating_changed.emit(old_r, new_r, new_r - old_r)
		server_rating_corrected.emit(old_r, new_r, new_r - old_r)

# --- 基本設定定数 ---
const K_BASE: float = 16.0
const MAX_TIME: float = 180.0
const BASE_HUNTER_COUNT: int = 4
const HUNTER_COUNT_WEIGHT: float = 50.0  # 鬼が1人増減するごとの仮想レート補正値
const TOUCH_TRANSFER_RATIO: float = 0.3 # 捕獲成功時に協力者からトドメ役に渡す獲得レート比率

# --- レート帯（ティア）定義 ---
# 境界値は下の BONUS_FULL_BELOW / BONUS_ZERO_AT と意図的に一致させている
# （「ゴールド以下は伸びやすい／ダイヤ以上は真剣勝負」と一言で説明できるように）。
const TIERS: Array[Dictionary] = [
	{"id": &"bronze",   "name": "ブロンズ",  "min": 0,    "color": Color(0.80, 0.50, 0.28)},
	{"id": &"silver",   "name": "シルバー",  "min": 1200, "color": Color(0.78, 0.80, 0.85)},
	{"id": &"gold",     "name": "ゴールド",  "min": 1400, "color": Color(1.00, 0.80, 0.25)},
	{"id": &"platinum", "name": "プラチナ",  "min": 1600, "color": Color(0.55, 0.90, 0.95)},
	{"id": &"diamond",  "name": "ダイヤ",    "min": 1800, "color": Color(0.55, 0.70, 1.00)},
	{"id": &"master",   "name": "マスター",  "min": 2000, "color": Color(0.85, 0.45, 1.00)},
]

# --- 低レート帯ボーナス定義 ---
# 序盤（シルバー以下）は純増寄りに、上位帯（ダイヤ以上）は完全ゼロサムに、
# 1400〜1800 の間を線形に減衰させる。挿入位置は calculate_all_rating_changes() の
# 「7. トドメの貢献度再分配」より後（= 6のゼロサム誤差補正で作った値を保ったまま、
# 参加報酬として純粋に上乗せする。トドメ役に持って行かれるべきものではないため）。
const BONUS_FULL_BELOW: float = 1400.0   # これ以下は満額（シルバー以下）
const BONUS_ZERO_AT: float = 1800.0      # これ以上は完全ゼロサム（ダイヤ以上）
const BONUS_MAX_POINTS: float = 6.0      # 満額時、Runner 1人が受け取る基準ボーナス
const BONUS_LOSS_TILT: float = 0.5       # 負けた側を厚くする係数（連敗で沈むのを防ぐ）


## レート帯（ティア）のインデックスを返す（0=ブロンズ, 5=マスター）
static func tier_index(rating: int) -> int:
	var idx := 0
	for i in range(TIERS.size()):
		if rating >= int(TIERS[i]["min"]):
			idx = i
	return idx


static func tier_id(rating: int) -> StringName:
	return TIERS[tier_index(rating)]["id"]


static func tier_name(rating: int) -> String:
	return TIERS[tier_index(rating)]["name"]


static func tier_color(rating: int) -> Color:
	return TIERS[tier_index(rating)]["color"]


## 指定ティアの表示用レート範囲。上限が無い最上位ティアは y = -1
static func tier_range(idx: int) -> Vector2i:
	var lo: int = TIERS[idx]["min"]
	var hi := -1
	if idx + 1 < TIERS.size():
		hi = int(TIERS[idx + 1]["min"]) - 1
	return Vector2i(lo, hi)


## 2人のレートが同じマッチに参加してよい実力差か（tolerance = 許容ティア差）
static func is_rating_compatible(host_rating: int, my_rating: int, tolerance: int = 0) -> bool:
	return absi(tier_index(host_rating) - tier_index(my_rating)) <= tolerance


## レートに応じたボーナス係数（1.0 = 満額, 0.0 = ゼロサム）。1400→1800 で線形減衰
static func bonus_weight(rating: float) -> float:
	if rating >= BONUS_ZERO_AT:
		return 0.0
	if rating <= BONUS_FULL_BELOW:
		return 1.0
	return (BONUS_ZERO_AT - rating) / (BONUS_ZERO_AT - BONUS_FULL_BELOW)


## 陣営内の1人あたりのボーナス量。side_score はその陣営のスコア(0..1)で、
## 負けた側（スコアが低い側）ほど厚く上乗せする
static func _bonus_for(rating: float, side_score: float, team_size: int) -> float:
	return BONUS_MAX_POINTS * bonus_weight(rating) * (1.0 + BONUS_LOSS_TILT * (1.0 - side_score)) / float(team_size)


## 全員のレートと試合結果を受け取り、全員分のレート変動値を一括計算する
## @param runner_rating: Runner のレート
## @param hunter_ratings: Hunter 全員のレート配列
## @param survival_time: 生存時間（秒、最大180.0）
## @param toucher_index: タッチした Hunter のインデックス（未捕獲または CPU の場合は -1）
## @param apply_bonus: false にすると低レート帯ボーナスを適用しない従来の厳密ゼロサム計算になる
## @return: {"runner_delta": float, "hunter_deltas": Array[float], "bonus_runner": float,
##           "bonus_hunters": Array[float], "bonus_total": float}
static func calculate_all_rating_changes(
	runner_rating: float,
	hunter_ratings: Array[float],
	survival_time: float,
	toucher_index: int = -1,
	apply_bonus: bool = true
) -> Dictionary:
	var n: int = hunter_ratings.size()
	if n == 0:
		return {"runner_delta": 0.0, "hunter_deltas": [], "bonus_runner": 0.0, "bonus_hunters": [], "bonus_total": 0.0}
	
	survival_time = clampf(survival_time, 0.0, MAX_TIME)
	
	# 1. 試合時間によるスコア算出 (0.0 〜 1.0)
	# 逃げ切り: 1.0 / 捕獲時: 生存時間に応じた部分点 (最大0.5)
	var sr: float = 1.0
	if survival_time < MAX_TIME:
		sr = 0.5 * (survival_time / MAX_TIME)
	var sh: float = 1.0 - sr
	
	# 2. 非対称Kファクターの設定（ゼロサムを担保: K_R = N * K_H）
	var k_runner: float = K_BASE * sqrt(float(n))
	var k_hunter: float = K_BASE / sqrt(float(n))
	
	# 3. 人数補正（N=4を基準とし、鬼が多いほど鬼の仮想レートが上がる）
	var sum_hunter_rating: float = 0.0
	for r in hunter_ratings:
		sum_hunter_rating += r
	var avg_hunter_rating: float = sum_hunter_rating / float(n)
	var n_offset: float = HUNTER_COUNT_WEIGHT * float(n - BASE_HUNTER_COUNT)
	var effective_hunter_team_rating: float = avg_hunter_rating + n_offset
	
	# 4. Runner の期待勝率とレート変動
	var er: float = 1.0 / (1.0 + pow(10.0, (effective_hunter_team_rating - runner_rating) / 400.0))
	var runner_delta: float = k_runner * (sr - er)
	
	# 5. 各 Hunter のベースレート変動計算
	var hunter_deltas: Array[float] = []
	var sum_hunter_deltas: float = 0.0
	for i in range(n):
		var effective_hi: float = hunter_ratings[i] + n_offset
		var e_hi: float = 1.0 / (1.0 + pow(10.0, (runner_rating - effective_hi) / 400.0))
		var d_hi: float = k_hunter * (sh - e_hi)
		hunter_deltas.append(d_hi)
		sum_hunter_deltas += d_hi
		
	# 6. 完全ゼロサム誤差補正（ロジスティック曲線の非線形性によるインフレ/デフレを完全防止）
	var error_pool: float = (-runner_delta) - sum_hunter_deltas
	var correction_per_hunter: float = error_pool / float(n)
	for i in range(n):
		hunter_deltas[i] += correction_per_hunter
		
	# 7. トドメの貢献度再分配（捕獲時 ＆ Hunter陣営がプラスの場合のみ）
	if survival_time < MAX_TIME and toucher_index >= 0 and toucher_index < n:
		var total_transfer: float = 0.0
		for i in range(n):
			if i != toucher_index and hunter_deltas[i] > 0.0:
				var transfer: float = hunter_deltas[i] * TOUCH_TRANSFER_RATIO
				hunter_deltas[i] -= transfer
				total_transfer += transfer
		hunter_deltas[toucher_index] += total_transfer

	# 8. 低レート帯ボーナス（序盤は純増、上位帯はゼロサムのまま）。
	# ここより前（6のゼロサム誤差補正・7のトドメ再分配）は一切変更しない。
	# ボーナスは「参加報酬」であり、error_pool の誤差補正に吸われても
	# トドメ役に持って行かれてもいけないため、必ず最後に加算する
	var bonus_runner := 0.0
	var bonus_hunters: Array[float] = []
	for i in range(n):
		bonus_hunters.append(0.0)
	if apply_bonus:
		bonus_runner = _bonus_for(runner_rating, sr, 1)
		runner_delta += bonus_runner
		for i in range(n):
			var b_h := _bonus_for(hunter_ratings[i], sh, n)
			bonus_hunters[i] = b_h
			hunter_deltas[i] += b_h
	var bonus_total := bonus_runner
	for b in bonus_hunters:
		bonus_total += b

	return {
		"runner_delta": runner_delta,
		"hunter_deltas": hunter_deltas,
		"bonus_runner": bonus_runner,
		"bonus_hunters": bonus_hunters,
		"bonus_total": bonus_total
	}


## GameManager.peer_profiles（report_profile/_sync_profiles で各ピアから届く自己申告値。
## tier_lock の判定にも使っているのと同じ信頼境界）から相手陣営の実レート平均を算出する。
## 対応する申告が無い相手（CPU代行など）は母数から除外し、1人も見つからなければ
## apply_match_end() 側のデフォルトと揃えて 1500 にフォールバックする
func opponent_avg_rating(is_runner: bool) -> int:
	var target_ids: Array[int] = []
	if is_runner:
		for id in GameManager.player_ids():
			if id != GameManager.runner_id:
				target_ids.append(id)
	else:
		target_ids.append(GameManager.runner_id)
	var sum := 0
	var n := 0
	for id in target_ids:
		var p: Dictionary = GameManager.peer_profiles.get(id, {})
		if p.has("rating"):
			sum += int(p["rating"])
			n += 1
	return int(round(float(sum) / n)) if n > 0 else 1500


## 単一プレイヤー向けのレート変動量計算（HUD / クライアント用ラッパー）
## - is_runner: 自身が Runner だったか
## - is_winner: 自身が勝利したか
## - survival_time: 試合継続時間（秒、最大180.0）
## - hunter_count: 参加していた Hunter の人数
## - is_tagger: (Hunter の場合) 自身が実際に Runner をタッチしたか
## - my_rating: 自身の現在のレート
## - opponent_avg_rating: 相手陣営の平均レート
func calculate_rating_delta(
	is_runner: bool,
	is_winner: bool,
	survival_time: float,
	hunter_count: int,
	is_tagger: bool = false,
	my_rating: int = 1500,
	opponent_avg_rating: int = 1500
) -> int:
	hunter_count = maxi(1, hunter_count)
	survival_time = clampf(survival_time, 0.0, MAX_TIME)
	
	# 逃げ切り（Runnerが最後まで生き残った試合）は survival_time を必ず満額(MAX_TIME)に
	# 正規化する。is_runner == is_winner は「Runner勝利」または「Hunter敗北」の
	# 両方を一つの条件で拾う（Hunterが敗者になるのはRunnerの逃げ切り(TIME_UP)しか
	# あり得ない。Runner離脱(RUNNER_LEFT)はレート非対象として hud.gd 側でそもそも
	# ここに来ない）。Runner自身の端末とHunter自身の端末とで、同じ「逃げ切り」という
	# 結果に対し必ず同じ sr=1.0 / sh=0.0 が使われるようにするのが目的。かつては
	# Hunter側だけ `MAX_TIME - 0.1` にずらしていたため sh≈0.5（ほぼ引き分け扱い）になり、
	# Runnerが満額の勝利ボーナスを得る一方Hunterはほとんど減点されないという
	# 非対称が生じていた
	if is_runner == is_winner:
		survival_time = MAX_TIME

	# トドメ再分配（calculate_all_rating_changes 内の 7.）は「捕獲されたかどうか」で
	# 発生要否が決まる。ここを is_tagger で分岐すると、レートは各クライアントが
	# 自分の分だけ独立計算するため、トドメ役の端末では再分配後の値（ボーナス込み）を
	# 返す一方、協力者の端末では再分配自体が起きない未調整の満額を返してしまい、
	# 陣営合計が過大（ゼロサム崩れ）になる。捕獲があった試合では全員が同じ
	# toucher_idx=0 で計算し、target_idx の方でトドメ役か協力者かを読み分ける。
	#
	# 「捕獲されたか」は survival_time では判定しない（上の正規化で逃げ切り時は
	# 常に MAX_TIME になるため、`survival_time < MAX_TIME` では判定できない）。
	# is_runner と is_winner の食い違いは正規化の影響を受けない直接の捕獲判定
	var captured := is_runner != is_winner
	var toucher_idx := 0 if captured else -1

	if is_runner:
		var hunter_ratings: Array[float] = []
		for i in range(hunter_count):
			hunter_ratings.append(float(opponent_avg_rating))
		var res := calculate_all_rating_changes(float(my_rating), hunter_ratings, survival_time, toucher_idx)
		var total := int(round(res["runner_delta"]))
		_store_breakdown(total, int(round(res["bonus_runner"])))
		return total
	else:
		var hunter_ratings: Array[float] = []
		for i in range(hunter_count):
			hunter_ratings.append(float(my_rating))
		var res := calculate_all_rating_changes(float(opponent_avg_rating), hunter_ratings, survival_time, toucher_idx)
		var h_deltas: Array = res["hunter_deltas"]
		var h_bonus: Array = res["bonus_hunters"]
		var target_idx := 0 if is_tagger else mini(1, hunter_count - 1)
		if target_idx >= h_deltas.size():
			target_idx = 0
		var total := int(round(h_deltas[target_idx]))
		var bonus := int(round(h_bonus[target_idx])) if target_idx < h_bonus.size() else 0
		_store_breakdown(total, bonus)
		return total


## H-03: last_delta_breakdown の更新のみを行うヘルパー。base はここで
## total - bonus として求め、内訳を足し合わせた時に必ず合計と一致するようにする
func _store_breakdown(total: int, bonus: int) -> void:
	last_delta_breakdown = {"total": total, "base": total - bonus, "bonus": bonus}


## 試合終了時に呼び出し、ProfileManager および EosManager に反映する
## opponent_avg_rating: 相手陣営の実レート平均（GameManager.peer_profiles から呼び出し側が
## 算出して渡す）。未指定時のデフォルト1500は相手情報が無い異常系のフォールバックであり、
## 通常の対人戦では必ず実値を渡すこと（固定1500を使うとレート差がある対戦でゼロサムが崩れる）
func apply_match_end(
	is_runner: bool,
	is_winner: bool,
	survival_time: float,
	hunter_count: int,
	is_tagger: bool = false,
	opponent_avg_rating: int = 1500
) -> int:
	# ①CPU戦（round_is_ranked==false）は呼び出し漏れがあってもここで二重に防ぐ
	if not GameManager.round_is_ranked:
		var r := ProfileManager.rating
		rating_changed.emit(r, r, 0)
		_store_breakdown(0, 0)
		return 0
	var old_r := ProfileManager.rating
	var delta := calculate_rating_delta(
		is_runner,
		is_winner,
		survival_time,
		hunter_count,
		is_tagger,
		old_r,
		opponent_avg_rating
	)
	
	ProfileManager.apply_match_result(delta, is_winner, is_runner)
	var new_r := ProfileManager.rating

	# EOS Leaderboard にも更新を送信
	# (KAN-116: USE_LIVE_RATING_BACKEND = true の間は upload_rating() の中で送らずに戻る)
	EosManager.upload_rating(new_r)

	rating_changed.emit(old_r, new_r, delta)
	return delta


## C-03 R-3: rating_report.gdのRPCで届いた確定レートで、apply_match_end()が既に
## ローカル計算・反映した値を黙って補正する。ProfileManager反映・EOS Leaderboard
## 再アップロード(KAN-116 以降は USE_LIVE_RATING_BACKEND = false のときだけ)・シグナルemitを行う。R-4: 見た目上の変化(delta != 0)がある場合のみ
## server_rating_corrected を追加発火し、hud.gd(試合中トースト)/title.gd(起動時ダイアログ)
## がそれを購読して実際にユーザーへ知らせる
func apply_server_rating_correction(new_rating: int) -> void:
	var old_r := ProfileManager.rating
	ProfileManager.apply_server_rating_correction(new_rating)
	var new_r := ProfileManager.rating
	EosManager.upload_rating(new_r)
	rating_changed.emit(old_r, new_r, new_r - old_r)
	if new_r != old_r:
		server_rating_corrected.emit(old_r, new_r, new_r - old_r)
