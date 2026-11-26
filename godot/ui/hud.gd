# HUD（照搬網頁版 legacy/src/ui/HUD.js 與 css/style.css）：血條、武器、波次 / 擊殺 / 時間、FPS、版號、Boss 血條、
# 技能欄、屬性面板、橫幅、受擊暗角、浮動數字、暫停與結算畫面。只讀模擬狀態與事件，不修改模擬
class_name HUD
extends CanvasLayer

signal quit_requested   # 暫停畫面或主選單按下「離開遊戲」
signal title_requested  # 暫停畫面按下「回主選單」
signal practice_revive   # 武器測試場：按「立即復活」
signal retry_stage_requested   # 失敗畫面按「同一關重來」（開發用；main.gd 只在單機與房主時照做）
signal inventory_full(pickup_id: int)             # 本機玩家撿不下地上的道具：打開背包標出它（main.gd 接）
signal forge_opened                               # 本機玩家在鍛造祭壇按 F：打開背包（main.gd 接，Build 改版第 8 步）

# 暫停畫面的操作說明，依類別分行（手動分行：中文自動折行會斷在詞中間）
const CONTROLS_TEXT := "移動　WASD 移動 · 滑鼠瞄準 · 空白鍵 跳躍 · Shift 翻滾 · Ctrl 跑步（切換）\n戰鬥　左鍵攻擊 · 右鍵特殊技（拿盾時按住格擋，格擋中左鍵招架） · 1~3 按鍵袋的技能 · Q 治療藥水\n互動　F 撿道具 / 開祭壇與石棺 / 遺物（R 重骰） / 按住救援隊友 · Tab 背包與屬性（左鍵拿起 / 放下、右鍵直接裝上）\n其他　Esc 選單 · M 靜音 · R 重新開始 · F2 顯示判定 · F3 除錯移速 +50% · F4 放入下一個道具 · F5 清空道具（F3~F5 單機才有）"
const PAUSE_CONTROLS_FONT := 24   # 介於 FONT_NOTE 與 FONT_BODY：最長一行在最大檔仍塞得進 1920 寬（檢查「主選單」量暫停畫面）
const FPS_INTERVAL := 0.5
const HP_GHOST_SPEED := 0.5      # 殘影每秒縮短的比例
const BOSS_GHOST_SPEED := 0.3
const BOSS_BAR_DELAY := 0.3      # Boss 爬出後多久才顯示血條
const BANNER_TIME := 1.6
const VIGNETTE_TIME := 0.45
const GAME_OVER_DELAY := 0.7     # 死亡後幾秒顯示結算
const HINT_MARGIN := 16.0         # 開背包時新手提示和屬性面板、背包之間留的空隙
const HINT_BOTTOM := 150.0        # 新手提示的下緣離畫面底部多少
const BOSS_NAME := "亡骸騎士"     # 測試場地波次的 Boss（darkFantasy.js 的 names.boss）
# 介面程式碼裡寫死的中文字（橫幅、浮動文字、場上文字、連線面板、遊玩紀錄…；資料表以外的）：開場預熱用（v0.37.2）
# check.gd 會掃 ui/ 的字串，缺字就列出來，加到這裡
const UI_CHARS := "挑統凱此碑佔含決誤互立即般共砧升級—羈絆算階鑲輪　！才湧先（），、：·…一了人入力上下亡口士已弓不中之內化友手主出功加包去外打未生用示穴丟全合同在多成曳有次死色西住作你利完投攻沒狂見走足使來到受始尚往怪或房拖明東果武波版物的空近金前屍度按挖活看秒美背要重面音頁個倒冤員害射效時格能起陣停動區啟基帶掉救敗旋條殺現第被設通速連備勝圍單選腦和玩返擇方式缺少虛擬只就復提援稀等著詞越進開間隊傷搬新會準落號裝裡路遊墓實幣滿種網需魂墳層撐暫暴獎碼範線靠骷器戰撿擋輸靜骸勵戲擊礎轉離騎關難繼續髏顯體本局累計過複紀錄貼聊天軟報給我們剩行平均幀卡頓超應快照長觀滑鼠左右鍵切換職業好消待還測試場重置樁回主選單木總樂畫陰源・介想意反對取噴發巡邏膨脹犬守話又頭肥羊園狼原形占拿件夠直接將群配跟事抓倉庫顏詛咒觸適任何修飾每翻滾魔放那隻身位袋數值道具亮標題管狀量機堆痕框掛其底併檢視模盅骰子刻技擲白顆門點片字清券大家暗撞比隨部招強；疊灰是別當×威普自留鎖免費花張法蓄甩後保再他＋可以「」紅最→建議這也蓋與閉逛地圖傳說順葫蘆三兩各盾護血命冷卻−移減退綠藍紫橘菁英"

const VIGNETTE_SHADER := """
shader_type canvas_item;
uniform float strength = 0.0;
void fragment() {
	vec2 d = abs(UV - 0.5) * 2.0;
	float edge = smoothstep(0.55, 1.05, max(d.x, d.y));
	COLOR = vec4(1.0, 0.0, 0.0, edge * 0.55 * strength);
}
"""

var world: World
var camera: Camera3D
var local_peer := World.HOST_PEER_ID   # 這台電腦的玩家（連線時由 main.gd 設定）
var net_panel := NetPanel.new()
var main_menu := MainMenu.new()   # 開場的主選單（v0.39.0）
var class_select := ClassSelect.new()   # 選角畫面（2026-10-27）：主選單「單人遊戲」與連線大廳共用

var _hp: Dictionary
var _hp_ghost := 1.0
var _mana: Dictionary   # 血條下面的魔力條
var _weapon := UiKit.label("", 16)
var _souls := UiKit.label("", 18, UiKit.SOUL)
var _coins := UiKit.label("", 18, UiKit.GOLD)   # 本局拿到的金幣（局外貨幣）
var _world_labels := WorldLabels.new()
var threat_marks := ThreatMarks.new()   # 視野外出招的提示（角色周圍朝那個方向的弧）
var interact_list := InteractList.new()   # 按得到 F 的東西有兩個以上時角色旁的列表（main.gd 把滾輪 / 上下鍵與 F 接過去）
var inventory_panel := InventoryPanel.new()   # Tab 開關（main.gd 接到輸入）
var forge_panel := ForgePanel.new()           # 鍛造祭壇：站在祭壇旁開背包時，兩格放武器 → 挑詞條 → 合成（Build 改版第 8 步；放在背包左邊，main.gd 接到輸入）
var relic_panel := RelicPanel.new()           # 遺物的 N 選 1（Build 改版第 6 步；main.gd 接到輸入）
var dice_panel := DicePanel.new()             # 骰子模式的擲骰、倒數、獎勵與戰鬥中的右鍵說明（main.gd 接到輸入）
var dice_loadout := DiceLoadoutPanel.new()    # 骰子模式的「骰子與武器」面板（Tab，取代背包；跟屬性面板一起開關）
var dice_props := DiceProps.new()             # 骰子模式的桌邊配件：上方階段條、左下角色卡（取代左上血條）、右下的牌與籌碼
var _relic_bag := false                       # 背包是遺物面板自動打開的（選完 / 關掉時一起關）
var _wave := UiKit.label("", 22)
var _kills := UiKit.label("", 16)
var _time := UiKit.label("", 16)
var _fps := UiKit.label("", 12)
var _mute := UiKit.label("", 12, Color(1, 1, 1, 0.75))
var _top_right := VBoxContainer.new()         # 右上的小地圖、層數、擊殺、時間…：背包靠右貼邊、蓋不滿，開著時藏起來（不然字從背包右緣露出來）
var minimap := Minimap.new()
var _boss_box := VBoxContainer.new()
var _boss_name := UiKit.label("", 18)
var _boss: Dictionary
var _boss_ghost := 1.0
var _spectate := UiKit.label("", 22, Color.WHITE, 3)   # 觀戰中：看的是誰、怎麼切換
var _dig_box := VBoxContainer.new()   # 挖墳進度條（v0.38.0）：事件進行中所有人都看得到
var _dig_name := UiKit.label("", 20, UiKit.GOLD)
var _vote := UiKit.label("", 24, UiKit.GOLD)   # 前往下一層的投票（多人）
var _dig: Dictionary
var _skill_bar := SkillBar.new()
var _stats_panel := StatsPanel.new()
var _floaters := Floaters.new()
var _banner := UiKit.label("", 48, Color.WHITE, 4)
var _vignette := ColorRect.new()
var _game_over := ColorRect.new()
var _pause_nav: MenuNav   # 鍵盤：暫停畫面與結算畫面的按鈕，WASD 選、F 按（MenuNav）
var _result_nav: MenuNav
var result_panel := ResultPanel.new()   # 結算畫面的內容：墓碑頁與詳細統計（放在 _game_over 這塊底色上）
var can_retry := true            # 本機能不能決定重來 / 重新開始（單機與房主；main.gd 每幀設）：客戶端只看得到提示
var last_report := ""              # 上次複製的文字（測試用）
var run_log := RunLog.new()
var level_transition := LevelTransition.new()   # 換小關 / 換層的收圈過場
var _frame_clock := FrameClock.new()   # 遊玩紀錄的幀時間用實際間隔（delta 遇到慢幀會失真）
var profile: Profile                # 局外存檔（v0.45，main.gd 給）：結算畫面顯示累計金幣；null = 不顯示累計
var _floor_coins := 0               # 剛過關拿到的金幣：同一步的 floor:started 橫幅一起顯示
var _pause := ColorRect.new()
var _pause_title := UiKit.label("已暫停", UiKit.FONT_TITLE, Color.WHITE, 3)
var _pause_hint := UiKit.label("按 Esc 繼續", UiKit.FONT_NOTE)
var _pause_seed := UiKit.label("", UiKit.FONT_NOTE, Color(0.82, 0.76, 0.66))   # 這一局的種子（回報 bug 時對配置用）
var _quit_button := UiKit.button("離開遊戲")
var _title_button := UiKit.button("回主選單")
var test_panel := TestPanel.new()   # 武器測試場：左上的測試面板（在測試場、背包沒開才顯示，main.gd 接訊號）
var _top_left := VBoxContainer.new()   # 左上的血條、魔力條、武器、靈魂、金幣（測試面板接在它下面）
var revive_button := UiKit.button("立即復活")   # 武器測試場：自己倒地 / 死掉時畫面中央出現（main.gd 每幀設顯示）
var _pause_net_slot := VBoxContainer.new()   # 暫停畫面放連線面板的位置（連線中顯示人數與離開連線）
var _reset_hints_button := UiKit.button("重新顯示提示")
var _settings_button := UiKit.button("設定")
var settings_panel := SettingsPanel.new()   # 設定頁（2026-10-27）：主選單首頁與暫停畫面的「設定」打開
var hints := Hints.new()   # 新手提示框（v0.31.0）
var _loading := ColorRect.new()   # 開場預熱時蓋住畫面（v0.37.0）；底下先畫一次會用到的中文字，字形在這時候產生
var _tags := PlayerTags.new()
var health_bars := HealthBars.new()   # 頭頂血條（v0.43.0）；main.gd 接上 WorldView.hidden_ids
var _fps_timer := 0.0
var _fps_frames := 0
var _game_over_delay := -1.0     # 死亡後倒數顯示結算；負數 = 沒有在倒數（重新開始時取消）
var _banner_tween: Tween
var _vignette_tween: Tween


func setup(p_world: World, p_camera: Camera3D) -> void:
	world = p_world
	camera = p_camera
	_floaters.camera = p_camera
	_tags.world = p_world
	_tags.camera = p_camera
	health_bars.world = p_world
	health_bars.camera = p_camera
	_world_labels.world = p_world
	_world_labels.camera = p_camera
	_world_labels.interact_list = interact_list
	threat_marks.world = p_world
	threat_marks.camera = p_camera
	threat_marks.settings = settings_panel
	interact_list.world = p_world
	interact_list.camera = p_camera
	inventory_panel.world = p_world
	minimap.world = p_world


# 場上文字跟著模型淡入淡出（WorldView.fade_level）
func set_label_fade(fade_of: Callable) -> void:
	_world_labels.fade_of = fade_of


# 觀戰（本機陣亡後看隊友，0 = 沒在觀戰）：上方中央顯示看的是誰；場上文字與名牌改用他的視野
func set_spectating(peer_id: int) -> void:
	_world_labels.view_peer = peer_id
	_tags.view_peer = peer_id
	var target: Player = world.players.get(peer_id) if world != null and peer_id != 0 else null
	_spectate.visible = target != null
	if target != null:
		_spectate.text = "觀戰中：%s　滑鼠左右鍵或 A / D 切換" % _tag_of(target.id)


func set_local_peer(peer_id: int) -> void:
	local_peer = peer_id
	_tags.local_peer = peer_id
	health_bars.local_peer = peer_id
	_world_labels.local_peer = peer_id
	threat_marks.local_peer = peer_id
	interact_list.local_peer = peer_id
	inventory_panel.local_peer = peer_id


func local_player() -> Player:
	return world.players.get(local_peer) if world != null else null


static func seed_text(w: World) -> String:
	return "種子 %d" % w.run_seed if w != null else ""


# 選單（Esc）：單機時是暫停畫面；連線時遊戲不會停，標題改成「選單」
func show_menu(visible_: bool, title: String = "已暫停", hint: String = "按 Esc 繼續") -> void:
	_reset_hints_button.text = "重新顯示提示"
	_pause_title.text = title
	_pause_seed.text = seed_text(world)
	_pause_hint.text = hint
	if not visible_:
		settings_panel.close()   # 連線時選單關掉（Esc 已被設定頁吃掉，這裡是別的原因關選單）；先關，關的時候會把暫停畫面叫回來
	_pause.visible = visible_
	# 單機的暫停畫面不放連線面板（開房 / 加入改從主選單），連線中才顯示人數與離開連線
	net_panel.visible = net_panel.mode != &"single" or net_panel.get_parent() != _pause_net_slot


# 設定頁：打開時把底下的選單（暫停畫面或主選單）收起來、關掉時叫回來，畫面上只有一層壓黑
func _open_settings(opener: Control) -> void:
	opener.visible = false
	settings_panel.show()
	settings_panel.closed.connect(func() -> void: opener.visible = true, CONNECT_ONE_SHOT)


# 主選單：打開時連線面板搬到多人頁，關掉時搬回暫停畫面
func show_title(on: bool, page: StringName = &"home") -> void:
	_in_title = on
	main_menu.visible = on
	class_select.close()   # 大廳的選角畫面由 main.gd 依連線狀態再打開
	main_menu.show_page(page)
	var slot: Control = main_menu.net_slot if on else _pause_net_slot
	if net_panel.get_parent() != slot:
		net_panel.reparent(slot, false)
	if on:
		_pause.visible = false
		net_panel.visible = true


var _play := Control.new()   # 遊戲中的介面那一層（_init）
var _in_title := false        # 在主選單流程裡（show_title）：從主選單打開的設定頁也算，遊戲中的介面一起藏


# 在建構時就建好介面（不等 _ready），HUD 一建立就能更新與接收事件
func _init() -> void:
	var root := Control.new()
	root.set_anchors_preset(Control.PRESET_FULL_RECT)
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(root)
	# 遊戲中的介面（血條、小地圖、技能欄、骰子配件、背包…）放一層：主選單、選角開著時整層藏起來
	# （試玩 2026-11-26：主選單背後透出血條、小地圖、技能欄，像疊錯層）；過場、結算、選單、讀取在這層上面
	_play.set_anchors_preset(Control.PRESET_FULL_RECT)
	_play.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(_play)

	_vignette.set_anchors_preset(Control.PRESET_FULL_RECT)
	_vignette.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var mat := ShaderMaterial.new()
	mat.shader = Shader.new()
	mat.shader.code = VIGNETTE_SHADER
	_vignette.material = mat
	_play.add_child(_vignette)
	_play.add_child(threat_marks)   # 在血條、名牌與場上文字底下
	_play.add_child(health_bars)   # 在名牌與場上文字底下
	_play.add_child(_tags)
	_play.add_child(_world_labels)
	_play.add_child(interact_list)
	_play.add_child(_floaters)

	# 左上：血條、武器、靈魂、金幣（操作說明只在暫停畫面）
	var tl := _top_left
	tl.position = Vector2(16, 16)
	tl.add_theme_constant_override(&"separation", 8)
	_hp = UiKit.bar(Vector2(280, 26), UiKit.HP_BG, UiKit.HP_FILL, 3)
	tl.add_child(_hp.root)
	_mana = UiKit.bar(Vector2(280, 18), UiKit.MANA_BG, UiKit.MANA_FILL, 3)
	_mana.ghost.visible = false
	_mana.root.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	tl.add_child(_mana.root)
	tl.add_child(_weapon)
	tl.add_child(_souls)
	tl.add_child(_coins)
	_hp.root.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN   # 武器名稱較寬時血條不跟著拉長
	_play.add_child(tl)

	# 右上：波次、擊殺、時間、FPS、版號
	var tr := _top_right
	tr.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT, Control.PRESET_MODE_MINSIZE, 16)
	tr.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	tr.add_theme_constant_override(&"separation", 2)
	var version := UiKit.label("v" + GameVersion.VERSION, 12, Color(1, 1, 1, 0.6), 1)
	minimap.local_player = local_player
	minimap.size_flags_horizontal = Control.SIZE_SHRINK_END
	tr.add_child(minimap)
	for l: Label in [_wave, _kills, _time, _fps, version, _mute]:
		l.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		tr.add_child(l)
	_fps.modulate.a = 0.6
	_play.add_child(tr)

	# 上方中央：挖墳進度條，下面是 Boss 血條（兩個都有時往下排）
	var top := VBoxContainer.new()
	top.set_anchors_and_offsets_preset(Control.PRESET_CENTER_TOP, Control.PRESET_MODE_MINSIZE, 18)
	top.grow_horizontal = Control.GROW_DIRECTION_BOTH
	top.add_theme_constant_override(&"separation", 14)
	top.mouse_filter = Control.MOUSE_FILTER_IGNORE
	dice_props.track.visible = false
	top.add_child(dice_props.track)   # 骰子模式的階段條：最上面，挖墳與 Boss 血條往下排
	_spectate.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_spectate.visible = false
	top.add_child(_spectate)
	_dig_name.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_dig_box.add_child(_dig_name)
	_dig = UiKit.bar(Vector2(560, 22), UiKit.DIG_BG, UiKit.GOLD, 3)
	_dig.text.add_theme_font_size_override(&"font_size", 16)
	_dig_box.add_child(_dig.root)
	_dig_box.visible = false
	top.add_child(_dig_box)
	_vote.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_vote.visible = false
	top.add_child(_vote)
	_boss_name.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_boss_box.add_child(_boss_name)
	_boss = UiKit.bar(Vector2(560, 16), UiKit.BOSS_BG, UiKit.BOSS_FILL, 3)
	_boss_box.add_child(_boss.root)
	_boss_box.visible = false
	top.add_child(_boss_box)
	_play.add_child(top)

	# 左上、血條與武器名稱下面：武器測試場的測試面板（Esc 回主選單）；畫面中央的立即復活
	test_panel.set_anchors_and_offsets_preset(Control.PRESET_TOP_LEFT, Control.PRESET_MODE_MINSIZE, 16)
	test_panel.visible = false
	_play.add_child(test_panel)
	revive_button.set_anchors_and_offsets_preset(Control.PRESET_CENTER, Control.PRESET_MODE_MINSIZE)
	revive_button.grow_horizontal = Control.GROW_DIRECTION_BOTH
	revive_button.grow_vertical = Control.GROW_DIRECTION_BOTH
	revive_button.pressed.connect(practice_revive.emit)
	revive_button.visible = false
	_play.add_child(revive_button)

	# 下方中央：技能欄
	_skill_bar.set_anchors_and_offsets_preset(Control.PRESET_CENTER_BOTTOM, Control.PRESET_MODE_MINSIZE, 20)
	_skill_bar.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_skill_bar.grow_vertical = Control.GROW_DIRECTION_BEGIN
	_play.add_child(_skill_bar)

	# 遺物的 N 選 1：打開時自動打開背包，卡片直排在背包（含腳邊框）左邊、上下置中（位置每幀算，_place_relic）
	relic_panel.visibility_changed.connect(_on_relic_visibility)

	# 下方中央、技能欄上面：新手提示（v0.31.0）
	hints.set_anchors_and_offsets_preset(Control.PRESET_CENTER_BOTTOM, Control.PRESET_MODE_MINSIZE, int(HINT_BOTTOM))
	hints.grow_horizontal = Control.GROW_DIRECTION_BOTH
	hints.grow_vertical = Control.GROW_DIRECTION_BEGIN
	_play.add_child(hints)
	_play.add_child(relic_panel)
	_play.add_child(dice_props)   # 擲骰、選獎勵的遮罩蓋在它上面
	_play.add_child(dice_panel)
	dice_panel.hints = hints   # 擲骰、獎勵、刻面的操作說明也只教一次（同一份看過的紀錄）

	# 左側中央：屬性面板（Tab 開關）
	_stats_panel.set_anchors_and_offsets_preset(Control.PRESET_CENTER_LEFT, Control.PRESET_MODE_MINSIZE, 16)
	_stats_panel.grow_vertical = Control.GROW_DIRECTION_BOTH
	_stats_panel.visible = false
	_play.add_child(_stats_panel)

	# 右側中央：背包（I 開關，D3）
	# 對比頁 A：貼著畫面右邊、上下撐滿（中間內容太長就用滾輪捲），左半邊照常看得到戰場
	inventory_panel.set_anchors_and_offsets_preset(Control.PRESET_RIGHT_WIDE, Control.PRESET_MODE_MINSIZE, 24)
	inventory_panel.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	inventory_panel.visible = false
	_play.add_child(inventory_panel)
	# 骰子模式：同一個位置放「骰子與武器」面板（背包打不開）
	dice_loadout.set_anchors_and_offsets_preset(Control.PRESET_CENTER_RIGHT, Control.PRESET_MODE_MINSIZE, 24)
	dice_loadout.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	dice_loadout.grow_vertical = Control.GROW_DIRECTION_BOTH
	dice_loadout.visibility_changed.connect(func() -> void: _top_right.visible = not dice_loadout.visible)   # 同背包：右上的小地圖與字藏起來
	_play.add_child(dice_loadout)
	_play.add_child(inventory_panel.feet_panel)   # 腳邊框：浮在背包左邊，位置由背包每幀算
	inventory_panel.feet_avoid = _skill_bar
	inventory_panel.forge = forge_panel
	inventory_panel.visibility_changed.connect(func() -> void:
		_top_right.visible = not inventory_panel.visible
		if not inventory_panel.visible:
			_relic_bag = false)   # 玩家自己關了背包（Tab），之後選完遺物不再幫他開關
	forge_panel.bag = inventory_panel
	_play.add_child(forge_panel)

	# 橫幅（畫面 22% 高處）
	_banner.set_anchors_preset(Control.PRESET_FULL_RECT)
	_banner.anchor_top = 0.22
	_banner.anchor_bottom = 0.22
	_banner.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_banner.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_banner.modulate.a = 0.0
	_play.add_child(_banner)
	root.add_child(level_transition)   # 蓋在場上的介面與橫幅上面、結算與選單下面

	result_panel.copy_requested.connect(copy_report)
	result_panel.retry_requested.connect(retry_stage_requested.emit)
	result_panel.title_requested.connect(title_requested.emit)
	_pulse(result_panel.restart_hint)
	_build_overlay(_game_over, Color(40 / 255.0, 0, 0, 0.55), [])
	_game_over.add_child(result_panel)
	root.add_child(_game_over)
	_result_nav = MenuNav.new(_game_over)
	var pause_controls := UiKit.label(CONTROLS_TEXT, PAUSE_CONTROLS_FONT, Color.WHITE)
	pause_controls.add_theme_constant_override(&"line_spacing", 8)
	# 離開遊戲按鈕：網頁版不顯示（瀏覽器不允許網頁自己關閉）
	_quit_button.visible = not OS.has_feature("web")
	_quit_button.pressed.connect(quit_requested.emit)
	_title_button.pressed.connect(title_requested.emit)
	_pause_net_slot.add_child(net_panel)
	_reset_hints_button.text = "重新顯示提示"
	_reset_hints_button.pressed.connect(func() -> void:
		hints.reset_seen()
		_reset_hints_button.text = "提示已重設")
	_settings_button.pressed.connect(_open_settings.bind(_pause))
	_build_overlay(_pause, UiKit.MENU_DIM, [_pause_title, _pause_hint, _pause_seed, pause_controls, _pause_net_slot, _settings_button, _reset_hints_button, _title_button, _quit_button])
	_pause.mouse_filter = Control.MOUSE_FILTER_STOP   # 選單的按鈕與輸入框要能點
	root.add_child(_pause)
	_pause_nav = MenuNav.new(_pause)
	main_menu.visible = false
	main_menu.quit_pressed.connect(quit_requested.emit)
	main_menu.method_chosen.connect(net_panel.set_method)
	main_menu.settings_pressed.connect(_open_settings.bind(main_menu))
	root.add_child(main_menu)
	main_menu.single_pressed.connect(class_select.open_single)
	class_select.back_pressed.connect(class_select.close)
	root.add_child(class_select)
	root.add_child(settings_panel)
	main_menu.covers = [class_select, settings_panel]
	_build_overlay(_loading, Color(0.055, 0.04, 0.027, 1.0), [UiKit.label("準備中…", 28)])
	root.add_child(_loading)


# 開場預熱（v0.37.0）：on 時蓋住畫面；第一次打開時在蓋板上畫一次道具、怪物、提示會用到的字（幾乎透明），
# 動態字型的字形在這時候產生，之後第一次出現就不會卡
func set_loading(on: bool) -> void:
	if on and _loading.get_child_count() < 2:
		var box := VBoxContainer.new()
		box.modulate.a = 0.02
		box.mouse_filter = Control.MOUSE_FILTER_IGNORE
		var text := warm_text()
		var styles: Array = [[text, 16, 0], [text, 18, 0], [text, 20, 2], [text, 28, 2], [text, 48, 4]]
		styles.append_array(DicePanel.warm_big_text())   # 骰子模式的大字（倒數、清場、中獎橫幅）：字級不同，字形另外產生
		for style: Array in styles:
			var l := UiKit.label(style[0], style[1], Color.WHITE, style[2])
			l.autowrap_mode = TextServer.AUTOWRAP_ARBITRARY
			l.custom_minimum_size.x = 1800
			box.add_child(l)
		_loading.add_child(box)
	_loading.visible = on
	_world_labels.warm = warm_text() if on else ""   # 場上文字是描邊字，字形另外快取，用它自己的畫法預熱


# 會在遊戲中途第一次出現的字：道具名稱與說明、稀有度、怪物詞條與名字、武器詞條、新手提示、職業卡（F2）、怪物名稱、每層出口事件的文字
static func warm_text() -> String:
	var chars := {}
	for script: Script in [ItemDefs, MonsterRarityDefs, WeaponDropDefs, HintDefs, StatDefs, LootDefs, ClassDefs, WeaponDefs, EnemyDefs, EventDefs, DiceDefs]:
		_collect_chars(script.get_script_constant_map(), chars)
	_collect_chars(UI_CHARS, chars)
	var out := ""
	for ch: String in chars:
		out += ch
	return out


static func _collect_chars(v: Variant, chars: Dictionary) -> void:
	if v is String or v is StringName:
		for ch in String(v):
			if ch.unicode_at(0) > 127:
				chars[ch] = true
	elif v is Dictionary:
		for k: Variant in v:
			_collect_chars(v[k], chars)
	elif v is Array:
		for x: Variant in v:
			_collect_chars(x, chars)


func _ready() -> void:
	GameEvents.event_emitted.connect(_on_event)


# 新手提示放在下方中央；開著背包時改放在屬性面板與背包（含左邊的腳邊框）中間的空位，太長就換行（不被蓋住）
func _place_hints() -> void:
	var area := hints.get_parent_control().size
	var left := 0.0
	var right := area.x
	if inventory_panel.visible or dice_loadout.visible:   # 骰子模式的骰子與武器面板也在右邊：提示夾在兩個面板中間
		right = (_bag_left() if inventory_panel.visible else dice_loadout.position.x) - HINT_MARGIN
		if _stats_panel.visible:
			left = _stats_panel.position.x + _stats_panel.size.x + HINT_MARGIN
	hints.set_max_width(right - left)
	hints.position = Vector2((left + right - hints.size.x) / 2.0, area.y - HINT_BOTTOM - hints.size.y)   # 換行會改變高度：下緣固定、往上長


# 背包連同左邊的腳邊框（有東西才顯示）的左緣
func _bag_left() -> float:
	var x := inventory_panel.position.x
	if inventory_panel.feet_panel.visible:
		x = minf(x, inventory_panel.feet_panel.position.x)
	return x


# 遺物卡片：背包開著時直排在背包（含腳邊框）左邊、上下置中；背包沒開時在畫面中間
func _place_relic() -> void:
	var area := relic_panel.get_parent_control().size
	relic_panel.size = relic_panel.get_combined_minimum_size()
	var right := _bag_left() - 16.0 if inventory_panel.visible else (area.x + relic_panel.size.x) / 2.0
	relic_panel.position = Vector2(right - relic_panel.size.x, maxf(16.0, (area.y - relic_panel.size.y) / 2.0))


# 遺物面板出現時自動打開背包（看得到格子與羈絆）；選完 / 關掉時，自動打開的背包一起關（原本就開著的不關）
func _on_relic_visibility() -> void:
	if relic_panel.visible:
		if not inventory_panel.visible:
			set_bag_open(true)
			_relic_bag = true
	elif _relic_bag:
		set_bag_open(false)
		_relic_bag = false


# 背包與屬性面板一起開關（和 Tab 一樣）；main.gd 依背包有沒有開把滑鼠交給介面
# 自己被打到（不算持續傷害的一跳）：3 選 1 先不選（同 Esc，回去按 F 還是同一組）、背包與屬性面板關掉（同 Tab），手馬上回到戰鬥
# 持續傷害不關：中毒、燃燒的一跳一跳會讓背包在狀態結束前都打不開
func close_panels_on_hit() -> void:
	relic_panel.close()
	_relic_bag = false
	if inventory_panel.visible or _stats_panel.visible:
		set_bag_open(false)


func set_bag_open(open: bool) -> void:
	_stats_panel.visible = open
	inventory_panel.visible = open and not bag_hidden()


# 骰子模式沒有背包（§55）：Tab 只開屬性面板，背包怎樣都不打開
func bag_hidden() -> bool:
	return world != null and world.dice != null


func toggle_stats_panel() -> void:
	_stats_panel.visible = not _stats_panel.visible


func is_stats_panel_open() -> bool:
	return _stats_panel.visible


func _build_overlay(panel: ColorRect, color: Color, children: Array) -> void:
	panel.color = color
	panel.set_anchors_preset(Control.PRESET_FULL_RECT)
	panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	panel.visible = false
	var box := VBoxContainer.new()
	box.set_anchors_preset(Control.PRESET_FULL_RECT)
	box.alignment = BoxContainer.ALIGNMENT_CENTER
	box.add_theme_constant_override(&"separation", 8)
	for c: Control in children:
		if c is Label:
			c.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		box.add_child(c)
	panel.add_child(box)


func _pulse(l: Label) -> Label:
	var t := l.create_tween().set_loops()
	t.tween_property(l, ^"modulate:a", 0.4, 0.6)
	t.tween_property(l, ^"modulate:a", 1.0, 0.6)
	return l


# 暫停畫面、結算畫面的鍵盤操作（設定頁開著時暫停畫面是藏起來的，不收）；
# 連線時選單開著遊戲還在跑、WASD 要走路，這時選單只能用滑鼠
func _input(event: InputEvent) -> void:
	if _pause_nav == null:
		return
	var vp := get_viewport()
	if _menu_covered():
		return
	if _pause.visible:
		if net_panel.mode == &"single" and _pause_nav.handle(event, MenuNav.buttons_in(_pause), vp):
			vp.set_input_as_handled()
	elif _game_over.visible:
		if _result_nav.handle(event, MenuNav.buttons_in(_game_over), vp):
			vp.set_input_as_handled()


# 選角（含連線大廳）、設定頁蓋在暫停 / 結算畫面上面：底下的框收起、不收鍵盤（框是 top_level，被蓋住也照樣畫在最上面；2026-11-26 大廳中間留著暫停畫面的金框）
func _menu_covered() -> bool:
	return class_select.visible or settings_panel.visible


func _update_menu_nav() -> void:
	var covered := _menu_covered()
	if _pause.visible and not covered and net_panel.mode == &"single":   # 連線時暫停畫面只能用滑鼠（WASD 要走路），不畫框
		_pause_nav.refresh(MenuNav.buttons_in(_pause))
	else:
		_pause_nav.hide()
	if _game_over.visible and not _pause.visible and not covered:
		_result_nav.refresh(MenuNav.buttons_in(_game_over))
	else:
		_result_nav.hide()


func _process(delta: float) -> void:
	_play.visible = not (_in_title or main_menu.visible or class_select.visible)
	if _pause_nav != null:
		_update_menu_nav()
	var frame_seconds := _frame_clock.tick(delta)
	if level_transition.is_active():
		level_transition.update(delta, world, _transition_center())
	_update_fps(delta)
	test_panel.visible = test_panel.active and not inventory_panel.visible   # 開背包時讓位給左邊的屬性面板
	if test_panel.visible:
		test_panel.position.y = _top_left.position.y + _top_left.size.y + 12.0
	if _game_over_delay >= 0.0:
		_game_over_delay -= delta
		if _game_over_delay < 0.0:
			_game_over.visible = true
	var player := local_player() if world != null else null
	if player == null:
		dice_panel.visible = false
		dice_loadout.visible = false
		dice_props.refresh(null, null, false)
		return
	dice_panel.refresh(world, player, delta)
	dice_loadout.visible = bag_hidden() and _stats_panel.visible
	dice_props.refresh(world, player, _stats_panel.visible)
	if dice_loadout.visible:
		dice_loadout.refresh(world, player)
	_skill_bar.refresh(world, player)
	relic_panel.refresh(world, player)
	if relic_panel.visible:
		_place_relic()
	forge_panel.refresh(world, player, inventory_panel.visible)
	if forge_panel.visible:
		forge_panel.position = Vector2(inventory_panel.position.x - forge_panel.size.x - 16.0, 120.0)
	if not _pause.visible and not _game_over.visible and not main_menu.visible and not class_select.visible and not settings_panel.visible:   # 暫停、結算、主選單、選角、設定頁時提示不倒數、不記效能
		hints.set_paper(world.dice != null)
		hints.update(delta, world, player, inventory_panel.visible)
		if hints.visible:
			_place_hints()
		run_log.add_frame(frame_seconds, world.stats.time)
		run_log.track(world, world.stats.time)
	if _stats_panel.visible:
		_stats_panel.refresh(player)

	var ratio := player.hp / player.max_hp
	_hp_ghost = maxf(ratio, _hp_ghost - delta * HP_GHOST_SPEED)
	_set_bar(_hp, ratio, _hp_ghost)
	_hp.text.text = "%s / %s" % [UiKit.hp_text(player.hp), UiKit.hp_text(player.max_hp)]
	if player.shield >= 0.5:   # 骨製護盾（G4）：先用文字顯示
		_hp.text.text += "  盾 %s" % UiKit.hp_text(player.shield)
	var mana_max := maxf(player.max_mana(), 1.0)
	_set_bar(_mana, player.mana / mana_max, 0.0)
	_mana.text.text = "%d / %d" % [floori(player.mana + 1e-4), roundi(player.max_mana())]
	var inst := player.active_weapon()
	_weapon.text = "武器：" + (WeaponDropDefs.display_name(inst) if not inst.is_empty() else player.weapon.name)
	_weapon.add_theme_color_override(&"font_color", ItemDefs.RARITIES[inst.rarity].color if not inst.is_empty() else Color.WHITE)
	_souls.text = "靈魂 %d · 骰子 %d" % [world.souls, player.dice]
	_coins.text = "金幣 %d" % world.run_coins
	_souls.visible = world.dice == null   # 骰子模式沒有靈魂、金幣與遺物的重骰骰子（重擲券是右下的籌碼）
	for c: Control in [_hp.root, _mana.root, _weapon]:   # 骰子模式：血量、武器在左下的角色卡，沒有魔力
		c.visible = world.dice == null
	_coins.visible = world.dice == null
	_kills.visible = world.dice == null   # 骰子模式看不到擊殺數的用處（YangHsu 2026-11-24 照 Claude 的評估）
	var s := world.stats
	if world.has_floors():   # 挖墳地圖（D6）與小關：層數與難度
		_wave.text = "%s · 難度 %d" % [World.level_name(world.floor_num, world.stage_num), floori(world.difficulty())]
	else:
		_wave.text = "第 %d / %d 波" % [s.wave, world.spawner.total_waves()] if s.wave > 0 else "準備中"
	_kills.text = "擊殺 %d" % s.kills
	_time.text = UiKit.format_time(s.time)
	_update_boss(delta)
	_update_dig()


func _update_fps(delta: float) -> void:
	_fps_timer += delta
	_fps_frames += 1
	if _fps_timer >= FPS_INTERVAL:
		_fps.text = "FPS %d" % roundi(_fps_frames / _fps_timer)
		_fps_timer = 0.0
		_fps_frames = 0


# 目前這層 Boss 的名字（EnemyDefs 的 name）；沒有 Boss 實體（已移除）時用挖墳事件設定的那一種
func _boss_title() -> String:
	var boss := world.entities.get(world.boss_id) as Enemy if world != null else null
	var type: StringName = boss.type if boss != null else EventDefs.boss_type(world.floor_num)
	var def: Dictionary = EnemyDefs.def_of(type)
	if boss != null and def.has("form_names"):
		return def.form_names[boss.anim.get("form", 0)]   # 半血轉型態：守墓人 → 墓園狼人
	return def.get("name", BOSS_NAME)


func _update_boss(delta: float) -> void:
	var boss: Boss = world.entities.get(world.boss_id) as Boss
	_boss_box.visible = boss != null and not (boss.is_spawning() and boss.fsm.time < BOSS_BAR_DELAY) and not boss.is_patrolling()
	if boss == null:
		return
	var r := boss.hp / boss.max_hp
	_boss_ghost = maxf(r, _boss_ghost - delta * BOSS_GHOST_SPEED)
	_set_bar(_boss, r, _boss_ghost)
	_boss_name.text = _boss_title() + ("（狂暴）" if boss.is_enraged else "")
	_boss_name.add_theme_color_override(&"font_color", UiKit.BOSS_NAME_ENRAGED if boss.is_enraged else Color.WHITE)
	_boss.fill.color = UiKit.BOSS_FILL_ENRAGED if boss.is_enraged else UiKit.BOSS_FILL


# 挖墳進度條：事件開始後、出口打開前顯示（客戶端讀快照同步的進度）
func _update_dig() -> void:
	var ev := world.event
	_update_vote(ev)
	_dig_box.visible = DigEvent.enabled(world) and ev.state == DigEvent.ACTIVE
	if not _dig_box.visible:
		return
	_set_bar(_dig, ev.progress, ev.progress)
	_dig.text.text = "%d%%" % floori(ev.progress * 100.0)
	_dig_name.text = EventDefs.exit_style(world.floor_num).bar % [roundi(EventDefs.ERUPT.interval), roundi(EventDefs.ERUPT.progress * 100.0)]


# 投票中：誰發起、幾人同意、剩幾秒；自己還沒同意時提示 Enter / Esc，同意過的提示 Esc 取消
func _update_vote(ev: DigEvent) -> void:
	_vote.visible = world.has_floors() and ev.is_voting()
	if not _vote.visible:
		return
	var voters := 0
	for p in world.player_list:
		if not p.is_dead:
			voters += 1
	var by: Player = world.players.get(ev.vote_by)
	var who := _tag_of(by.id) if by != null else "隊友"
	var dest := "通關" if world.floor_num >= EventDefs.DIG.last_floor else "前往第 %d 層" % (world.floor_num + 1)
	if ev.vote_door >= 0 and ev.vote_door < DigEvent.doors(world).size():
		dest = WorldLabels.door_text(world, DigEvent.doors(world)[ev.vote_door])
	var ask := ""
	if ev.awaits_vote(local_peer):
		ask = "　[Enter] 同意　[Esc] 反對"
	elif ev.in_vote(world, local_peer):
		ask = "　[Esc] 取消"   # 同意過的（含發起人）也能反悔
	_vote.text = "%s 想%s（%d / %d 同意，%d 秒）%s" % [who, dest, ev.vote_yes.size(), voters, ceili(ev.vote_left), ask]


func _set_bar(bar: Dictionary, value: float, ghost: float) -> void:
	bar.fill.size.x = bar.width * clampf(value, 0.0, 1.0)
	bar.ghost.size.x = bar.width * clampf(ghost, 0.0, 1.0)


func _on_event(name: String, p: Dictionary) -> void:
	var me := local_player()
	if me != null:
		run_log.me_id = me.id
	run_log.on_event(world, name, p)
	match name:
		"entity:damaged":
			var target: Entity = world.entities.get(p.target_id) if world else null
			if target == null:
				return
			if not Vision.entity_visible(world, local_player(), target):   # 視野外的傷害數字不顯示（D2）
				return
			var is_player := target is Player
			var big: bool = p.get("is_heavy", false) or p.get("is_crit", false)
			var type_color: Color = StatDefs.DAMAGE_TYPES[StringName(p.damage_type)].color if p.has("damage_type") and not is_player else Color(0, 0, 0, 0)
			var style := &"player" if is_player else (&"crit" if big else (&"minor" if p.get("minor", false) else &"dmg"))
			_floaters.spawn(target, UiKit.dmg_text(p.amount), style, type_color)
			if target == local_player():
				_flash_vignette()
				if not p.get("minor", false) and p.amount > 0.0:
					close_panels_on_hit()
		"enemy:alerted":   # 怪群發現玩家：發現的那一隻頭上「!」（視野外不顯示）
			var foe: Entity = world.entities.get(p.entity_id) if world else null
			if p.get("loud", false) and foe != null and Vision.entity_visible(world, local_player(), foe):
				_floaters.spawn(foe, "!", &"alert")
		"entity:dodged":
			var target: Entity = world.entities.get(p.target_id) if world else null
			if target != null and Vision.entity_visible(world, local_player(), target):
				_floaters.spawn(target, "閃避", &"dmg")
		"player:blocked":
			var player: Entity = world.entities.get(p.player_id) if world else null
			if player != null:
				_floaters.spawn(player, "招架！" if p.perfect else "格擋", &"crit" if p.perfect else &"dmg")
		"entity:healed":
			var target: Entity = world.entities.get(p.target_id) if world else null
			if target != null and p.amount > 0:
				_floaters.spawn(target, "+" + UiKit.dmg_text(p.amount), &"heal")
		"player:saved":   # 守護亡靈 / 復活十字救下來（G5）
			var saved: Entity = world.entities.get(p.player_id) if world else null
			if saved != null and ItemDefs.ITEMS.has(StringName(p.item)):
				_floaters.spawn(saved, ItemDefs.ITEMS[StringName(p.item)].name + "！", &"heal")
		"inventory:full":
			if _is_local(p.player_id):
				_floaters.spawn(local_player(), "背包滿了", &"dmg")
				if p.get("pickup_id", 0) != 0:
					inventory_full.emit(p.pickup_id)
		"chest:denied":
			if _is_local(p.player_id):
				_floaters.spawn(local_player(), "靈魂不足（需要 %d）" % p.price, &"dmg")
		"chest:opened":
			if _is_local(p.player_id):
				var r := world.entities.get(p.get("relic_id", 0)) as Relic
				var what := "技能" if r != null and r.relic_kind == &"skill" else "道具"
				var mates := "（隊友靠近按 F 也能選）" if world.player_list.size() > 1 else ""
				_show_banner("開出%s遺物：選一個%s%s" % [what, what, mates], false, UiKit.GOLD)
		"skill:leveled":
			if _is_local(p.player_id):
				_show_banner("%s 升到 %d 級" % [ItemDefs.ITEMS[StringName(p.skill)].name, p.level], false, UiKit.GOLD)
		"skill:onCooldown":
			if _is_local(p.get("player_id", 0)):
				_skill_bar.flash(p.key, true)
		"skill:used":
			if _is_local(p.get("player_id", 0)):
				_skill_bar.flash(p.key, false)
		"player:downed":
			if _is_local(p.player_id):
				_show_banner("你倒下了！%d 秒內等隊友救援" % roundi(Config.REVIVE.down_time), true)
			else:
				_show_banner("%s 倒下了！靠近按住 F 救援" % _tag_of(p.player_id), true)
		"player:revived":
			_show_banner(("你被救起了" if _is_local(p.player_id) else "%s 被救起了" % _tag_of(p.player_id)), false, UiKit.GOLD)
		"wave:started":
			_show_banner("BOSS 戰：" + BOSS_NAME if p.is_boss else "第 %d / %d 波" % [p.wave, p.total], p.is_boss)
		"boss:enraged":
			_show_banner("狂暴化！", true)
		"boss:transformed":
			_show_banner("%s 現出原形！" % _boss_title(), true)
		"weapon:merged":
			if _is_local(p.player_id):
				var rarity: Dictionary = ItemDefs.RARITIES[StringName(p.rarity)]
				_show_banner("合成成功：%s %s" % [rarity.name, ItemDefs.ITEMS[StringName(p.base)].name], false, rarity.color)
		"inventory:denied":
			if _is_local(p.player_id):
				var why := "手上不能沒有武器：把倉庫的武器拖到武器框上換" if p.get("reason", "") == "main_empty" else "這裡放不下"
				_floaters.spawn(local_player(), why, &"dmg")
		"weapon:merge_denied":
			if _is_local(p.player_id):
				var why := "要站在鍛造祭壇旁才能合成" if p.get("reason", "") == "forge" else "不能合成（要同種、同稀有度）"
				_floaters.spawn(local_player(), why, &"dmg")
		"forge:opened":
			if _is_local(p.player_id):
				forge_opened.emit()
		"item:added":
			if _is_local(p.player_id):   # 別人撿到的不跳（連線時事件全廣播）
				var item: Dictionary = ItemDefs.ITEMS[StringName(p.item)]
				_show_banner("獲得 %s\n%s" % [item.name, item.desc], false, ItemDefs.RARITIES[item.rarity].color)
		"player:died":
			# 多人時有人真的死亡但隊友還在：只提示（全員倒下才是結算，見 game:defeat）
			if world.players.size() > 1 and world.is_any_player_alive():
				_show_banner(("你陣亡了：隊友撿起你的屍體帶到下一層，打倒冤魂就能復活" if _is_local(p.player_id) else "%s 陣亡了：撿起屍體帶到下一層" % _tag_of(p.player_id)), true)
		"event:started":
			_show_banner(EventDefs.exit_style(world.floor_num).started, true)
		"boss:aggro":
			_show_banner("%s 發現你了！" % _boss_title(), true)
		"boss:reward":
			_show_banner("擊敗 %s！掉落獎勵" % _boss_title(), false, UiKit.GOLD)
		"event:exit_open":
			_show_banner(EventDefs.exit_style(world.floor_num).opened, false, UiKit.GOLD)
		"vote:canceled":
			_show_banner("%s 反對，取消前往下一層" % _tag_of(p.player_id), true)
		"coins:gained":
			if p.reason == "floor":
				_floor_coins = p.amount
			elif local_player() != null:   # 全員各拿一份，所以誰撿到都跳在自己頭上
				_floaters.spawn(local_player(), "+%d 金幣" % p.amount, &"coin")
		"level:leaving":
			level_transition.start(p.cover, world)
		"dice:carved":   # 刻完面板直接關掉：橫幅告訴自己刻上了什麼、刻在第幾顆
			if me != null and p.get("player_id", -1) == me.id and p.has("face_id"):
				_show_banner("刻上了：%s（第 %d 顆骰子）" % [DiceDefs.name_of(StringName(p.face_id)), int(p.slot) + 1], false, UiKit.GOLD)
		"stage:started":
			level_transition.set_card(world, p.floor, p.stage, p.difficulty, p.get("reward", ""))
			var reward: String = p.get("reward", "")
			var got := ""
			if reward != "":
				got = "\n獲得：%s%s" % [UiKit.reward_name(world, StringName(reward)), UiKit.reward_amount(world, StringName(reward))]
			if me != null and me.loadout.merged and not me.loadout.locked_spots().is_empty():   # 背包合併過小關給三選一開格（快照可能還沒到，照鎖格判斷）
				got += "\n開格三選一：打開背包（Tab）挑一格"
			_show_banner("%s（基礎難度 %d）%s" % [World.level_name(p.floor, p.stage), p.difficulty, got], false, UiKit.GOLD)
		"floor:started":
			level_transition.set_card(world, p.floor, p.get("stage", 0), p.difficulty, "")
			var text := "%s（基礎難度 %d）" % [World.level_name(p.floor, p.get("stage", 0)), p.difficulty]
			if _floor_coins > 0:
				text += "\n過關 +%d 金幣" % _floor_coins
				_floor_coins = 0
			_show_banner(text, false, UiKit.GOLD)
		"ghost:spawned":
			_show_banner("%s 的冤魂出現了：打倒就能復活" % _tag_of(p.player_id), true)
		"game:defeat":
			var s: Dictionary = p.stats
			var place := World.level_name(s.get("floor", 1), s.get("stage", 0)) if world.has_floors() else "第 %d 波" % s.wave
			_set_game_over("你倒下了" if world.players.size() <= 1 else "全員倒下", "撐到 %s · 擊殺 %d · 時間 %s" % [place, s.kills, UiKit.format_time(s.time)], false, p, place)
			_game_over_delay = GAME_OVER_DELAY
		"game:victory":
			var s: Dictionary = p.stats
			var how := "通過第 %d 層" % s.get("floor", 1) if world.has_floors() else "擊敗 %s" % _boss_title()
			_set_game_over("勝利！", "%s · 擊殺 %d · 通關時間 %s" % [how, s.kills, UiKit.format_time(s.time)], true, p, "第 %d 層" % s.get("floor", 1) if world.has_floors() else _boss_title())
			_game_over.visible = true
		"game:paused":
			show_menu(p.paused)
		"audio:muted":
			_mute.text = "靜音（M）" if p.muted else ""
		"stage:retried":
			level_transition.cancel()
			_game_over_delay = -1.0
			_game_over.visible = false
			result_panel.copy_note.text = ""
			_hp_ghost = 1.0
			_boss_ghost = 1.0
			_floaters.clear()
			_show_banner("%s 重來（第 %d 次）" % [World.level_name(p.floor, p.stage) if world.has_floors() else "這一關", p.tries], false, UiKit.GOLD)
		"game:restart":
			level_transition.cancel()
			_game_over_delay = -1.0
			_game_over.visible = false
			result_panel.copy_note.text = ""
			_pause.visible = false
			_hp_ghost = 1.0
			_boss_ghost = 1.0
			_skill_bar.reset()
			_floaters.clear()


# 事件的 player_id 是實體 id
func _is_local(player_id: int) -> bool:
	var me := local_player()
	return me != null and me.id == player_id


func _tag_of(player_id: int) -> String:
	var peers: Array = world.players.keys()
	peers.sort()
	for i in peers.size():
		if world.players[peers[i]].id == player_id:
			return "P%d" % (i + 1)
	return "隊友"


# p：結算事件（run = RunStats.to_wire；沒帶的話用本機 World 的，客戶端那份只有職業與順序）；place：倒下 / 通過的地方
func _set_game_over(title: String, stats: String, victory: bool, p: Dictionary, place: String) -> void:
	run_log.result = title
	var run: Dictionary = p.get("run", world.run_stats.to_wire(world))
	result_panel.show_result(title, "%s · %s · %s" % [stats, coins_summary(), seed_text(world)], victory, run, local_peer, place, can_retry, run_log.summary_text())
	_game_over.color = Color(40 / 255.0, 30 / 255.0, 0, 0.5) if victory else Color(40 / 255.0, 0, 0, 0.55)


# 結算畫面的金幣：本局拿到多少、存檔累計多少（v0.45）
func coins_summary() -> String:
	var text := "金幣 本局 +%d" % world.run_coins
	if profile != null:
		text += "（累計 %d）" % profile.coins
	return text


# 結算畫面的「複製遊玩紀錄」：精簡文字放進剪貼簿，玩家貼到聊天軟體回報
func copy_report() -> void:
	last_report = run_log.report_text(world)
	DisplayServer.clipboard_set(last_report)
	result_panel.copy_note.text = "已複製，貼到聊天軟體回報給我們"


# 網頁版 @keyframes banner：0~15% 由 1.3 倍縮回並淡入，75% 後淡出
# 過場圓圈的圓心：自己的角色在畫面上的位置；沒有角色、相機不在場景樹裡（檢查）就用畫面中央
func _transition_center() -> Vector2:
	var me := local_player()
	var size := level_transition.size
	if me == null or camera == null or not camera.is_inside_tree():
		return size / 2.0
	var at := Vector3(me.pos.x, me.height + 0.8, me.pos.y)
	if camera.is_position_behind(at):
		return size / 2.0
	return camera.unproject_position(at)


func _show_banner(text: String, alert: bool, color := Color.WHITE) -> void:
	_banner.text = text
	_banner.add_theme_color_override(&"font_color", UiKit.ALERT if alert else color)
	_banner.pivot_offset = _banner.size / 2.0
	if _banner_tween:
		_banner_tween.kill()
	_banner.modulate.a = 0.0
	_banner.scale = Vector2.ONE * 1.3
	_banner_tween = create_tween()
	_banner_tween.set_parallel()
	_banner_tween.tween_property(_banner, ^"modulate:a", 1.0, BANNER_TIME * 0.15)
	_banner_tween.tween_property(_banner, ^"scale", Vector2.ONE, BANNER_TIME * 0.15).set_ease(Tween.EASE_OUT)
	_banner_tween.tween_property(_banner, ^"modulate:a", 0.0, BANNER_TIME * 0.25).set_delay(BANNER_TIME * 0.75)


func _flash_vignette() -> void:
	var mat: ShaderMaterial = _vignette.material
	if _vignette_tween:
		_vignette_tween.kill()
	mat.set_shader_parameter(&"strength", 1.0)
	_vignette_tween = create_tween()
	_vignette_tween.tween_method(func(v: float) -> void: mat.set_shader_parameter(&"strength", v), 1.0, 0.0, VIGNETTE_TIME).set_ease(Tween.EASE_OUT)
