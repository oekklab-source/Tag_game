extends Node

## KAN-115: 書き出しのときの feature タグ no_gem_purchase で、ジェムパック（実際のお金）を
## 売らないビルドを作れることの検証。itch.io の回答（KAN-23）が「不可」だった場合の保険。
##
##   pwsh tools/run_headless_test.ps1 res://tests/test_gem_purchase_switch.tscn
##
## feature タグは実行中に付け外しできないので、shop_screen.gd の gem_purchase_blocked_for_tests を
## add_child の前に立てて、タグ付きのビルドと同じ画面を作る。検証内容:
##   - 売らない理由の判定（Web 版の理由が先、タグだけなら専用の文言、どちらも無ければ売る）
##   - タグなし: ジェムパックの購入ボタンが押せ、ジェム購入の画面に注記が出ない（今までどおり）
##   - タグあり: 購入ボタンがすべて無効で、注記が出る。押しても購入確認（決済）へ進まない
##   - タグあり: ジェムで買う衣装は今までどおりまとめ買いに入る
## ProfileManager の値はメモリ上で書き換える。実セーブは末尾の SaveGuard が戻す。

const ShopScreenScript := preload("res://scenes/shop_screen.gd")

var passed_count := 0
var failed_count := 0


func _assert(condition: bool, msg: String) -> void:
	if condition:
		print("  [OK] %s" % msg)
		passed_count += 1
	else:
		printerr("  [FAIL] %s" % msg)
		failed_count += 1


func _ready() -> void:
	print("==================================================")
	print("【TEST】KAN-115: ジェム購入を止めるビルドの切り替え")
	print("==================================================")
	await get_tree().process_frame

	_test_block_note()
	if OS.has_feature("web"):
		print("Web 版ではタグに関係なく売らないため、画面の検証はデスクトップでのみ行う")
	else:
		await _test_shop(false)
		await _test_shop(true)

	print("==================================================")
	print("test_gem_purchase_switch 結果: PASS=%d, FAIL=%d" % [passed_count, failed_count])
	print("==================================================")
	if failed_count == 0:
		print("=> test_gem_purchase_switch: ALL PASSED")
	else:
		printerr("=> test_gem_purchase_switch: SOME TESTS FAILED")
	get_tree().quit()


func _test_block_note() -> void:
	print("\n--- gem_purchase_block_note() ---")
	_assert(ShopScreenScript.gem_purchase_block_note(false, false) == "", "Web 版でもタグ付きでもなければ売る")
	_assert(ShopScreenScript.gem_purchase_block_note(false, true) == ShopScreenScript.BUILD_GEM_PURCHASE_NOTE,
		"タグ付きのビルドは専用の文言で売らない")
	_assert(ShopScreenScript.gem_purchase_block_note(true, false) == ShopScreenScript.WEB_GEM_PURCHASE_NOTE,
		"Web 版は今までの文言で売らない")
	_assert(ShopScreenScript.gem_purchase_block_note(true, true) == ShopScreenScript.WEB_GEM_PURCHASE_NOTE,
		"Web 版の理由を先に出す")


func _test_shop(blocked: bool) -> void:
	print("\n--- ショップ画面（タグ%s） ---" % ("あり" if blocked else "なし"))
	ProfileManager.skin = 0
	ProfileManager.costume_id = CostumeCatalog.DEFAULT_ID
	ProfileManager.costume_colors = CostumeCatalog.default_colors(CostumeCatalog.DEFAULT_ID)
	ProfileManager.hat_id = HatCatalog.DEFAULT_ID
	ProfileManager.owned_costumes = CostumeCatalog.default_owned_ids()
	ProfileManager.owned_hats.assign(["none"])
	ProfileManager.premium_currency = 2000

	var shop: Control = load("res://scenes/shop_screen.tscn").instantiate()
	shop.gem_purchase_blocked_for_tests = blocked
	add_child(shop)
	await _frames(3)

	var buy_buttons: Array[Node] = shop.pack_row.find_children("*", "Button", true, false)
	_assert(buy_buttons.size() == CurrencyPackCatalog.ordered_ids().size(), "ジェムパックの数だけ購入ボタンがある")
	var all_disabled := true
	var any_disabled := false
	for b in buy_buttons:
		all_disabled = all_disabled and (b as Button).disabled
		any_disabled = any_disabled or (b as Button).disabled
	shop._open_gem_overlay()
	if blocked:
		_assert(all_disabled, "購入ボタンがすべて無効")
		_assert((buy_buttons[0] as Button).tooltip_text == tr(ShopScreenScript.BUILD_GEM_PURCHASE_NOTE),
			"購入ボタンのツールチップに理由が出る")
		_assert(shop.pack_status_label.text == tr(ShopScreenScript.BUILD_GEM_PURCHASE_NOTE),
			"ジェム購入の画面に理由が出る")
		shop._on_buy_pack_pressed(CurrencyPackCatalog.ordered_ids()[0], buy_buttons[0])
		_assert(not shop.confirm_overlay.visible, "押されても購入確認（決済）へ進まない")
	else:
		_assert(not any_disabled, "購入ボタンが押せる（今までどおり）")
		_assert(shop.pack_status_label.text == "", "ジェム購入の画面に注記が出ない")
	shop._close_gem_overlay()

	# ジェムで買う衣装は、タグの有無に関係なく今までどおり
	shop._on_costume_pressed(&"gold")
	await _frames(1)
	_assert(shop._cart_items().size() == 1 and not shop.checkout_btn.disabled,
		"ジェムで買う衣装はまとめ買いに入り、確定ボタンが押せる")

	shop.queue_free()
	await _frames(1)


func _frames(n: int) -> void:
	for i in n:
		await get_tree().process_frame

# --- 実セーブ(user://profile.json / settings.json)とクラウドセーブの保護 ---
# ラウンドを回さないテストでも、EOS にログインできる環境では起動時のクラウドセーブ同期が
# 実セーブを書き換える(2026-09-25 に boost_panel の実行中に実測)。どのテストが
# 踏むかを個別に見極めるより、全テストで一律に挟む。詳細は tests/save_guard.gd のヘッダ。
const _SaveGuard := preload("res://tests/save_guard.gd")
var _save_backup := {}


func _enter_tree() -> void:
	_save_backup = _SaveGuard.backup()


func _exit_tree() -> void:
	_SaveGuard.restore(_save_backup)
