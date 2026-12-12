# 非対称型3D鬼ごっこ Elo レーティング計算モデル仕様書

## 1. 概要と課題背景

本ゲームは **1人の逃走者 (Runner) vs 複数人の鬼 (Hunter)** による非対称型オンライン対戦ゲームです。

### 課題
1. **1 vs N の非対称性**: 参加人数の増減（2〜8人）によって逃走側の生存難易度が劇的に変動する。
2. **勝敗の連続性（試合時間）**: 制限時間3分（180秒）に対し、開始直後に捕まるのと終了間際まで逃げ粘るのとでは、同じ「Hunter勝利」でも双方のパフォーマンス（貢献度）が異なる。
3. **チーム内の貢献度格差**: 索敵・追い込みを担当したHunterと、実際に物理接触（タッチ）してトドメを刺したHunterの評価分配。
4. **レートのインフレ/デフレ防止**: 非対称なマッチングを繰り返しても、全体のレート総量が自然に維持されるゼロサム性（保存則）。

---

## 2. 数理モデル設計

### 2.1 試合時間依存スコア算出 ($S$)
試合結果を $0$ または $1$ の離散値ではなく、生存時間 $T$ (0〜180秒) に応じた連続的なスコアとして定義します。

- **Runner のスコア ($S_R$)**:
  $$S_R = \begin{cases} 0.5 \times \left( \frac{T}{180} \right) & (T < 180 \text{秒 : 捕獲}) \\ 1.0 & (T = 180 \text{秒 : 逃げ切り完全勝利}) \end{cases}$$
- **Hunter 陣営のスコア ($S_H$)**:
  $$S_H = 1.0 - S_R$$

> **設計意図**:
> - 捕まった場合でも、長く生き残るほど最大 0.5（引き分け相当）までスコアを獲得可能。
> - 鬼側は早期に捕獲するほど $1.0$ に近い高スコアを獲得。

---

### 2.2 非対称ゼロサム Kファクター
全体のレート総量を保存（ゼロサム）させるため、$K_R = N \times K_H$ の関係を人数スケーリングで成立させます。

- 基準係数: $K_{base} = 16.0$
- **Runner の Kファクター**: $K_R = K_{base} \times \sqrt{N}$
- **Hunter の Kファクター**: $K_H = K_{base} / \sqrt{N}$

---

### 2.3 参加人数ハンディキャップ補正
標準人数（Hunter 4人）を基準とし、鬼の人数 $N$ に応じて仮想レート補正 $O(N)$ を適用します。

$$O(N) = 50.0 \times (N - 4)$$
$$R_H^* = \left( \frac{1}{N} \sum_{i=1}^N R_{Hi} \right) + O(N)$$

- **Runner の期待勝率**:
  $$E_R = \frac{1}{1 + 10^{(R_H^* - R_R) / 400}}$$
- **各 Hunter $i$ の期待勝率**:
  $$E_{Hi} = \frac{1}{1 + 10^{(R_R - (R_{Hi} + O(N))) / 400}}$$

---

### 2.4 レート変動値 ($\Delta R$) と完全ゼロサム誤差補正

1. **基本変動値の計算**:
   $$\Delta R_R = K_R \times (S_R - E_R)$$
   $$D_{Hi} = K_H \times (S_H - E_{Hi})$$

2. **誤差プール補正（ゼロサムの厳密担保）**:
   ロジスティック曲線の非線形性による端数ズレを吸収するため、誤差を Hunter 全員に均等配分します。
   $$\text{Error} = (-\Delta R_R) - \sum_{i=1}^N D_{Hi}$$
   $$D_{Hi} \leftarrow D_{Hi} + \frac{\text{Error}}{N}$$

---

### 2.5 トドメ（タッチ）貢献度再分配

Hunter 陣営が勝利しレート獲得（プラス変動）が発生した場合のみ、協力者から一定割合をトドメ役に還元します。

- 移転比率: $\beta = 0.3$ (30%)
- トドメ以外の Hunter $j$ で $D_{Hj} > 0$ の場合:
  $$\text{Transfer}_j = D_{Hj} \times 0.3$$
  $$D_{Hj} \leftarrow D_{Hj} - \text{Transfer}_j$$
  $$D_{\text{Toucher}} \leftarrow D_{\text{Toucher}} + \sum \text{Transfer}_j$$

### 2.6 低レート帯ボーナス（序盤は純増、上位帯はゼロサム）

2.4節の誤差プール補正と2.5節のトドメ再分配で作った値は変更せず、**その後に**低レート帯向けのボーナスを加算する。挿入位置が前後すると成立しなくなる。

- **誤差プール補正より後でなければならない理由**: 補正より前にボーナスを乗せると、2.4節の誤差プール計算がボーナス込みの値を「誤差」とみなして打ち消してしまい、ボーナスが消える。
- **トドメ再分配より後でなければならない理由**: ボーナスは「参加報酬」であり、2.5節のトドメ移転（協力者からトドメ役へ30%移転）の対象になるべきではない。

$$w(R) = \begin{cases} 1.0 & (R \le 1400) \\ \dfrac{1800 - R}{1800 - 1400} & (1400 < R < 1800) \\ 0.0 & (R \ge 1800) \end{cases}$$

$$b(R, S) = B_{max} \times w(R) \times \left(1 + \tau \times (1 - S)\right) / |\text{陣営人数}|$$

- $B_{max} = 6.0$（満額時、Runner1人が受け取る基準ボーナス）
- $\tau = 0.5$（負けた側＝スコア $S$ が低い側を厚くする係数。連敗で沈むのを防ぐ）
- 判定基準は **参加者の平均レートではなく各プレイヤー個別のレート**。平均基準だと高レート帯に紛れた初心者が救済されない上、高レート部屋に低レート者を1人混ぜて全員分のボーナスを錬成する悪用が成立してしまうため。

$$\Delta R_R \leftarrow \Delta R_R + b(R_R, S_R)$$
$$D_{Hi} \leftarrow D_{Hi} + b(R_{Hi}, S_H)$$

$w(R)=0$（$R \ge 1800$、[5節](#5-レート帯ティア定義)のダイヤ以上）では加算量が0になり、**2.1〜2.5節のみで計算した従来の完全ゼロサムと1ptも変わらない**。実装は `calculate_all_rating_changes(..., apply_bonus: bool = true)` の `apply_bonus=false` で本節を無効化でき、既存テストのリグレッション確認に使っている。

---

## 3. シミュレーション検証

### 基準環境: Runner(1500) vs Hunter(1500 × 4人)（`apply_bonus=false`、2.1〜2.5節のみ）

$N=4, K_R=32.0, K_H=8.0, E_R=0.5, E_H=0.5$

| ケース | 生存時間 | Runner 変動 | タッチした鬼 | 協力した鬼 (各員) | 陣営合計 |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **① 2分捕獲** | 120秒 | **-5.33** | **+2.53** | **+0.93** (×3人) | **±0.00** (Zero-Sum) |
| **② 3分逃げ切り**| 180秒 | **+16.00** | **-4.00** | **-4.00** (×3人) | **±0.00** (Zero-Sum) |
| **③ 秒殺 (早期捕獲)**| 15秒 | **-14.67** | **+6.97** | **+2.57** (×3人) | **±0.00** (Zero-Sum) |
| **④ 終了直前捕獲** | 175秒 | **-0.44** | **+0.21** | **+0.08** (×3人) | **±0.00** (Zero-Sum) |

### 低レート帯ボーナスの効果（`apply_bonus=true`、2分捕獲・N=4のケースで比較）

> [!NOTE]
> このセクションの数値は、C-03(レートのサーバー権威化)設計時にTypeScript移植版の
> ゴールデンテストとして実装(`autoload/ranking_manager.gd`)と突き合わせた際、
> 旧版の表に計算誤りがあることが判明したため修正済み（2026-09-22）。$w(R)$列の値は
> 元々正しかった。実装を正としてこの表を書き換えている。

| 全員のレート | ティア | $w(R)$ | Runner 変動（ボーナス込み） | 陣営合計（Net） |
| :--- | :--- | :--- | :--- | :--- |
| 1300 | シルバー | 1.00 | -5.33 → **+2.67** | **+15.00**（純増） |
| 1500 | ゴールド | 0.75 | -5.33 → **+0.67** | **+11.25**（純増） |
| 1700 | プラチナ | 0.25 | -5.33 → **-3.33** | **+3.75**（純増） |
| 2000 | マスター | 0.00 | -5.33 → **-5.33**（不変） | **±0.00**（Zero-Sum） |

---

## 5. レート帯（ティア）定義

マッチングとボーナス判定の両方で使うレート帯を [autoload/ranking_manager.gd](file:///c:/sandbox/Tag_Game/autoload/ranking_manager.gd) の `TIERS` に一元定義している。境界値は2.6節のしきい値（1400 / 1800）と意図的に一致させており、`tests/rating_model.gd` の `test_tier_boundaries_match_bonus_thresholds()` でずれが起きた瞬間に落ちるようにしている。

| ティア | レート範囲 |
| :--- | :--- |
| ブロンズ | 〜1199 |
| シルバー | 1200〜1399 |
| ゴールド（初期値1500） | 1400〜1599 |
| プラチナ | 1600〜1799 |
| ダイヤ（ここからゼロサム） | 1800〜1999 |
| マスター | 2000〜 |

---

## 6. 適用範囲・既知の制約

- **VS CPU戦には適用しない**: `GameManager.round_is_ranked` が真（オンライン対戦かつ人間の対戦相手が1人以上）のときのみ `RankingManager.apply_match_end()` を呼ぶ。ソロ練習（CPU戦）ではレート・戦績とも変動しない。
- **ランクマッチのCPU鬼は「平均レートのプレースホルダ」として $N$ に数える（C-03 R-11）**: 人間の鬼が `MAX_HUNTERS`(=3) 未満のランクマッチは残り枠をCPU鬼が埋める。この人数はクライアント側の楽観計算では `GameManager.round_hunter_count`（CPU込み）として使われるため、サーバーへも `cpu_hunter_count` として送り、`buildHunterRatings()` が**人間の鬼の平均レート**を持つプレースホルダを $N$ に足して揃える。平均を使うので 2.3節の $R_H^*$（鬼レートの平均 + $O(N)$）は人間だけの場合と変わらず、Runner側の期待勝率は厳密に一致する。**CPU鬼ぶんの増減は捨てる**ので、その分だけ2.4節のゼロサムは漏れる（例: 人間の鬼1人 + CPU2体なら、鬼陣営が本来受け取る増減の 2/3 が消える）。これはクライアント側の既存挙動と同じで、「クライアントとサーバーが同じ値を出すこと」を優先した結果。
  - **CPU鬼がトドメを刺した試合**（`tagger_id == -1`）は `toucher_puid = null` で報告する。サーバーは toucher が null なら2.5節のトドメ再分配を行わないため、「誰も30%の上乗せを受け取らない捕獲試合」として処理される。C-03 R-3時点ではこの試合を報告自体スキップしていたが、小規模ランクマッチでは普通に起こり「負けてもレートが動かない試合」が発生していたため R-11 で解消した。
- **レートはサーバー権威化済み（C-03）**: ランクマッチ(`round_is_ranked`)の結果は、ホストが `autoload/game/rating_report.gd` 経由で `service/rating-api` の `/report-match` へ報告する（対戦相手の切断時は `autoload/game/host_migration.gd` 経由で `/report-disconnect-penalty`）。クライアント側の `calculate_rating_delta()` によるローカル計算はもはや最終値ではなく、D1側の確定計算が完了するまでの**楽観表示**に過ぎない。サーバーの確定値は `_apply_rating_correction` RPC で全ピアの `ProfileManager.rating` へ黙って上書き配布される（詳細は7節）。残存リスク（ホスト単独報告は複数アカウントの結託によるねつ造を防げない構造的限界）は `docs/SECURITY_NOTES.md` の項目7を参照。
- **鬼側の楽観表示はサーバー確定値と一致しないことがある**: `calculate_rating_delta()` の鬼側は「味方の鬼は全員自分と同レート」と仮定して $N$ 個複製する（Runner側は `opponent_avg_rating` を複製する）。そのため**人間の鬼が2人以上いてレートがばらついている試合は、$N$ を揃えても原理的に数Pt食い違う**。最終値はサーバーが `_apply_rating_correction` RPC で配るので実害は「補正トーストが出る」ことだけだが、`autoload/ranking_manager.gd` の `server_rating_corrected` のコメントが言う「通常は一致する」はこの条件付きである点に注意（R-11でコメントを実態に合わせて書き直した）。
- **各クライアントが自分の取り分だけを独立計算する**: レート変動値はRPCで同期されず、Runner/Hunterそれぞれが `calculate_rating_delta()` を自分の端末でローカルに呼ぶ。そのため、同一の試合結果（例: 逃げ切り）に対してRunner側とHunter側で異なる `survival_time` を渡すと評価が食い違う恐れがある。`calculate_rating_delta()` は `is_runner == is_winner`（逃げ切り）の場合に `survival_time` を必ず `MAX_TIME` へ正規化することで、Runner視点・Hunter視点のどちらで計算しても同じ `sr=1.0 / sh=0.0` になることを担保している（回帰テスト: `tests/rating_model.gd` の `test_clean_escape_symmetric_across_clients()`）。

---

## 7. コード構成と呼び出し方法

- **コア実装**: [autoload/ranking_manager.gd](file:///c:/sandbox/Tag_Game/autoload/ranking_manager.gd)
  - `calculate_all_rating_changes(...)`: 全員分のレート変動を一括算出（`apply_bonus`で2.6節のボーナス有無を切替）
  - `calculate_rating_delta(...)`: 単一プレイヤー用のラッパー
  - `apply_match_end(...)`: 試合終了時に ProfileManager / EosManager へ自動反映
  - `tier_index(...)` / `tier_id(...)` / `tier_name(...)` / `tier_color(...)` / `is_rating_compatible(...)`: レート帯（ティア）判定
- **検証テスト**: [tests/rating_model.gd](file:///c:/sandbox/Tag_Game/tests/rating_model.gd)

### サーバー権威化レイヤー (C-03)

上記のコア計算は「サーバー確定前の楽観表示」を作るためにクライアント側で使われ続けているが、
最終的な確定値は以下の経路でサーバー(Cloudflare Workers + D1)から配布される。

- **ホスト側の報告**: [autoload/game/rating_report.gd](file:///c:/sandbox/Tag_Game/autoload/game/rating_report.gd) — `GameManager._end_round()` からホストのみが `report_match_result()` を fire-and-forget で呼び、`service/rating-api` の `/report-match` へ送る。成功時は `@rpc("authority","call_local","reliable") _apply_rating_correction()` で確定値を全ピアへ配布し、`ProfileManager`/`RankingManager` の専用補正関数（`apply_server_rating_correction()`）が上書きする。
- **切断ペナルティの報告**: [autoload/game/host_migration.gd](file:///c:/sandbox/Tag_Game/autoload/game/host_migration.gd) — 対戦相手の切断時は `/report-disconnect-penalty` へ、`match_id` はクライアントから送らせず、サーバーが対象PUID・役割・時間バケツ(5分)から決定的に導出する（C-03 R-10のv2形式。詳細は `docs/SECURITY_NOTES.md` 項目3）。
- **HTTPクライアント**: [autoload/rating_backend_client.gd](file:///c:/sandbox/Tag_Game/autoload/rating_backend_client.gd) — `service/rating-api` の全エンドポイント（`/report-match` `/report-disconnect-penalty` `/claim-initial-rating` `/rating` `/leaderboard-top`）を呼ぶ薄いクライアント。
- **サーバー実装**: [service/rating-api/](file:///c:/sandbox/Tag_Game/service/rating-api/) — このファイルの§2〜§5と同じ計算式のTypeScript移植版（`src/rating_model.ts`）をゴールデンテストとして持つ。まだ実運用デプロイはされておらず、`autoload/backend_config.gd` の `USE_LIVE_RATING_BACKEND` フラグ（現状 `false`）でクライアント側の参照先を切り替える。
- **補正UX**: `scenes/title.gd` の `RatingSyncDialog`（起動時の未反映補正の通知）、`scenes/hud.gd` の対戦中トースト（`_apply_rating_correction` RPC受信時）、`scenes/ranking_dialog.gd`（`USE_LIVE_RATING_BACKEND` かつEOS接続時は `/leaderboard-top` を、それ以外はEOS Leaderboardsを表示）。EOS Stats（`PlayerRating`）への送信（`EosManager.upload_rating()`）も、表示と対にして `USE_LIVE_RATING_BACKEND` が false のときだけ行う（KAN-116。true の間に送ると、誰も読まない EOS のランキングに PUID とレートが載り、プライバシーポリシー 3.5 と食い違う）。
