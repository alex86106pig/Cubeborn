# 骰子模式的桌邊配件（docs/系統說明.md §55「桌邊配件」；對比頁方案 1，YangHsu 2026-11-20 選）：
#   上方中央：階段條（帶隊 → 擲骰 → 開打 → 清場 → 獎勵），現在那一步亮起、左邊寫第幾場（track，HUD 放進上方中央那一欄）
#   左下：角色卡：武器名稱、血量是紅籌碼（每枚 = 最大生命的 1/10）、護盾是藍籌碼、下面寫數字；骰子模式取代左上的血條
#   右下：這一場的牌：普攻卡、右鍵技能卡（骰到的招、幾個、威力、組合），下面一排效果籌碼與重擲券（拿到重擲券時一枚籌碼從畫面中間飛進來）
#   右鍵卡就是右鍵的技能格：冷卻蓋在卡上（技能欄不再畫左右鍵，YangHsu 2026-11-24 照 Claude 的評估：兩邊寫一樣的）；
#   籌碼只畫圖示與數字，滑鼠指著才寫完整的字
# 擲骰、倒數時也擺著（擲骰畫面不再自己寫結果）；選獎勵、開著骰子與武器面板（Tab）時收起來，免得疊在一起
# 字級只用開場預熱過的（HUD.set_loading：16 / 18 / 20 / 28），第一次出現才不會卡
class_name DiceProps
extends Control

const STEPS := ["帶隊", "擲骰", "開打", "清場", "獎勵"]
const CHIPS := 10                     # 血量籌碼總數（每枚 = 最大生命的 1/10）
const CHIP_STACK := 5                 # 一疊幾枚
const PAPER := UiKit.PAPER            # 卡片紙色（全部畫面共用的桌遊風格，UiKit）
const PAPER_LIT := UiKit.PAPER_LIT    # 骰到技能的右鍵卡
const PAPER_EDGE := UiKit.PAPER_EDGE
const INK := UiKit.INK                # 卡片上的字
const INK_SUB := UiKit.INK_SUB
const HP_CHIP := Color("c23b3b")
const SHIELD_CHIP := Color("3f7fc0")
const EFFECT_CHIP := Color("2f6f9a")
const TICKET_CHIP := Color("5b3f8f")
const FLY_TIME := 0.6                 # 拿到重擲券的籌碼飛多久（清場 1.5 秒內飛完、彈完）
const FLY_START_SCALE := 1.5

var track := PhaseTrack.new()
var hero := PanelContainer.new()
var hand := VBoxContainer.new()       # 右下：牌與籌碼
var hero_name := UiKit.label("", 20, INK, 0)
var hp_chips := ChipStacks.new(HP_CHIP)
var shield_chips := ChipStacks.new(SHIELD_CHIP)
var hp_text := UiKit.label("", 18, INK_SUB, 0)
var skill_card := PanelContainer.new()
var skill_name := UiKit.label("", 28, INK, 0)
var skill_sub := UiKit.label("", 16, INK_SUB, 0)
var basic_card := PanelContainer.new()
var basic_sub := UiKit.label("", 16, INK_SUB, 0)
var chips_row := HFlowContainer.new()
var chip_texts: Array[String] = []    # 這一幀擺了哪些籌碼（效果與重擲券的完整說明，滑鼠指著顯示；檢查讀）
var skill_cd := CdMask.new()          # 右鍵卡上的冷卻遮罩
var ticket_fly := FlyChip.new()       # 拿到重擲券：一枚籌碼從畫面中間飛進右下的重擲券（取代獎勵標題寫「重擲券 +1」）
var _chips_key := ""
var _last_charges := -1               # 上一幀的重擲券張數（-1 = 剛開始，不飛）
var _fly_tween: Tween


func _init() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	set_anchors_preset(Control.PRESET_FULL_RECT)

	# 左下：角色卡
	hero.add_theme_stylebox_override(&"panel", paper_box(PAPER))
	hero.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_LEFT, Control.PRESET_MODE_MINSIZE, 16)
	hero.grow_vertical = Control.GROW_DIRECTION_BEGIN
	hero.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var hbox := VBoxContainer.new()
	hbox.add_theme_constant_override(&"separation", 4)
	hbox.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hero_name.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	hbox.add_child(hero_name)
	var stacks := HBoxContainer.new()
	stacks.add_theme_constant_override(&"separation", 10)
	stacks.mouse_filter = Control.MOUSE_FILTER_IGNORE
	stacks.add_child(hp_chips)
	stacks.add_child(shield_chips)
	hbox.add_child(stacks)
	hp_text.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	hbox.add_child(hp_text)
	hero.add_child(hbox)
	add_child(hero)

	# 右下：右鍵技能卡、普攻卡，下面效果籌碼與重擲券
	hand.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_RIGHT, Control.PRESET_MODE_MINSIZE, 16)
	hand.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	hand.grow_vertical = Control.GROW_DIRECTION_BEGIN
	hand.add_theme_constant_override(&"separation", 8)
	hand.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var cards := HBoxContainer.new()
	cards.add_theme_constant_override(&"separation", 10)
	cards.alignment = BoxContainer.ALIGNMENT_END
	cards.mouse_filter = Control.MOUSE_FILTER_IGNORE
	basic_card.add_child(_card_body("左鍵　普攻", basic_sub, null))
	skill_card.add_child(_card_body("右鍵", skill_sub, skill_name))
	skill_card.add_child(skill_cd)
	for c: PanelContainer in [basic_card, skill_card]:
		c.custom_minimum_size = Vector2(140, 0)
		c.mouse_filter = Control.MOUSE_FILTER_IGNORE
		cards.add_child(c)
	basic_card.add_theme_stylebox_override(&"panel", paper_box(PAPER))
	hand.add_child(cards)
	chips_row.alignment = FlowContainer.ALIGNMENT_END
	chips_row.custom_minimum_size.x = 310
	chips_row.add_theme_constant_override(&"h_separation", 6)
	chips_row.add_theme_constant_override(&"v_separation", 6)
	chips_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hand.add_child(chips_row)
	add_child(hand)
	ticket_fly.visible = false
	add_child(ticket_fly)


static func paper_box(color: Color, edge: Color = PAPER_EDGE, width: int = 2) -> StyleBoxFlat:
	return UiKit.paper_box(color, edge, width)


func _card_body(head: String, sub: Label, big: Label) -> VBoxContainer:
	var v := VBoxContainer.new()
	v.add_theme_constant_override(&"separation", 2)
	v.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var h := UiKit.label(head, 16, INK_SUB, 0)
	v.add_child(h)
	if big != null:
		v.add_child(big)
	sub.autowrap_mode = TextServer.AUTOWRAP_OFF
	v.add_child(sub)
	return v


# 每幀（HUD）：panels_open = 屬性面板 / 骰子與武器面板開著
func refresh(world: World, me: Player, panels_open: bool) -> void:
	var dice := world.dice if world != null else null
	visible = dice != null and me != null
	track.visible = visible
	if not visible:
		_last_charges = -1
		return
	track.set_step(step_of(dice.phase), dice.fights + (1 if dice.phase == DiceRun.EXPLORE else 0))
	var cards_on := dice.phase != DiceRun.REWARD and not panels_open
	hero.visible = cards_on
	hand.visible = cards_on
	var charges := dice.charges_of(me)
	if _last_charges >= 0 and charges > _last_charges and cards_on:   # 到上限（3 張）沒有多拿就不飛
		fly_ticket(charges - _last_charges)
	_last_charges = charges
	if not cards_on:
		return
	var inst := me.active_weapon()
	hero_name.text = WeaponDropDefs.display_name(inst) if not inst.is_empty() else me.weapon.name
	var unit := me.max_hp / CHIPS
	hp_chips.set_count(ceili(me.hp / unit - 1e-4) if me.hp > 0.0 else 0, CHIPS)
	var shields := mini(ceili(me.shield / unit - 1e-4), CHIPS) if me.shield >= 0.5 else 0
	shield_chips.visible = shields > 0
	shield_chips.set_count(shields, shields)
	hp_text.text = "%s / %s" % [UiKit.hp_text(me.hp), UiKit.hp_text(me.max_hp)] + ("　盾 %s" % UiKit.hp_text(me.shield) if shields > 0 else "")
	var s := dice.seat_of(me)
	var res: Dictionary = s.result
	if dice.phase == DiceRun.ROLL and s.rolled and not dice.waiting:   # 擲骰時：骰子停好就照朝上的面寫（按完成才定，但擲骰畫面不再自己寫結果）
		res = DiceDefs.evaluate(s.up_faces(), me.weapon_id, s.choice)
	_show_skill(res)
	_show_basic(me)
	_show_chips(res.get("effects", {}), dice.charges_of(me))
	var key := me.cd("player.special")
	skill_cd.set_cd(world.cooldowns.remaining(key), 1.0 - world.cooldowns.progress(key) if world.cooldowns.remaining(key) > 0.0 else 0.0)


# 階段條第幾步（DiceRun 的階段）
static func step_of(phase: StringName) -> int:
	match phase:
		DiceRun.ROLL, DiceRun.COUNTDOWN:
			return 1
		DiceRun.FIGHT:
			return 2
		DiceRun.CLEAR:
			return 3
		DiceRun.REWARD:
			return 4
	return 0


func _show_skill(res: Dictionary) -> void:
	var lit: bool = not res.is_empty() and res.count > 0
	if res.is_empty():
		skill_name.text = "還沒擲"
		skill_sub.text = ""
	elif res.count <= 0:
		skill_name.text = "沒中"
		skill_sub.text = "這場只能普攻"
	else:
		var tier := DiceDefs.tier_of(res.tier_count)
		skill_name.text = DiceDefs.name_of(res.skill)
		var sub := "×%d　%s ×%s" % [res.count, tier.name, str(tier.mul)]
		for c: StringName in res.get("combos", []):
			sub += "\n" + DiceDefs.COMBOS[c].name
		skill_sub.text = sub
	skill_card.add_theme_stylebox_override(&"panel", paper_box(PAPER_LIT if lit else PAPER, UiKit.GOLD if lit else PAPER_EDGE, 3 if lit else 2))


# 普攻卡：威力倍率；短弓多寫箭袋剩幾支（技能欄的左鍵格原本寫的）
func _show_basic(me: Player) -> void:
	var text := "×%s" % str(DiceDefs.BASIC_ATTACK_MUL)
	if me.weapon.attack.has("quiver"):
		text += "　裝填中" if me.reload_timer > 0.0 else "　箭 %d" % me.quiver
	basic_sub.text = text


# 效果籌碼一枚一種效果（圖示 + 數值，指著寫完整的字），最後一枚是重擲券（寫幾張，0 張變淡）；內容變了才重建
func _show_chips(effects: Dictionary, charges: int) -> void:
	var texts: Array[String] = []
	var shorts: Array[String] = []
	var icons: Array = []
	var colors: Array[Color] = []
	for id: StringName in effects:
		var full := DiceDefs.effect_text(id, effects[id])
		texts.append(full)
		shorts.append(short_number(full))
		icons.append(FaceIcons.texture(id))
		colors.append(EFFECT_CHIP)
	texts.append("重擲券 ×%d：免費重擲用完可以花一張再丟（每關 +2、打完一場 +1、最多 3）" % charges)
	shorts.append("×%d" % charges)
	icons.append(null)
	colors.append(TICKET_CHIP if charges > 0 else Color(TICKET_CHIP, 0.4))
	var key := "|".join(texts)
	if key == _chips_key:
		return
	_chips_key = key
	chip_texts = texts
	for c in chips_row.get_children():
		c.queue_free()
	for i in texts.size():
		chips_row.add_child(Chip.new(shorts[i], icons[i], colors[i], texts[i]))


# 重擲券籌碼從畫面中間飛到右下最後一枚（重擲券），到了那枚彈一下；目標每一步重算（籌碼這一幀才重建、還沒排好位置）
func fly_ticket(n: int) -> void:
	ticket_fly.text = "+%d" % n
	ticket_fly.visible = true
	ticket_fly.queue_redraw()
	if _fly_tween != null:
		_fly_tween.kill()
	var from := get_viewport_rect().size / 2.0
	_fly_tween = create_tween()
	_fly_tween.tween_method(func(t: float) -> void:
		ticket_fly.position = from.lerp(ticket_center(), ease(t, 0.5)) - FlyChip.SIZE / 2.0
		ticket_fly.scale = Vector2.ONE * lerpf(FLY_START_SCALE, 1.0, t), 0.0, 1.0, FLY_TIME)
	_fly_tween.tween_callback(func() -> void:
		ticket_fly.visible = false
		var chip := _ticket_chip()
		if chip != null:
			chip.pivot_offset = chip.size / 2.0
			chip.scale = Vector2.ONE * FLY_START_SCALE
			chip.create_tween().tween_property(chip, ^"scale", Vector2.ONE, 0.25))


# 右下重擲券那枚籌碼的中心（畫面座標）；籌碼還沒建好就用籌碼列的右端
func ticket_center() -> Vector2:
	var chip := _ticket_chip()
	if chip != null:
		return chip.global_position + Vector2(Chip.DISC / 2.0, Chip.DISC / 2.0)
	return chips_row.global_position + Vector2(chips_row.size.x - Chip.DISC / 2.0, Chip.DISC / 2.0)


func _ticket_chip() -> Control:
	for i in range(chips_row.get_child_count() - 1, -1, -1):
		var c := chips_row.get_child(i) as Control
		if not c.is_queued_for_deletion():
			return c
	return null


# 「傷害 +10%」→「+10%」：籌碼上只寫數字（第一段帶數字的字），找不到就整句
static func short_number(text: String) -> String:
	var re := RegEx.create_from_string("[+\\-−]?[0-9]+(\\.[0-9]+)?%?")
	var m := re.search(text)
	return m.get_string() if m != null else text


# 上方中央的階段條：五個點連成一條線、下面寫名稱，現在那一步放大塗金；左邊寫第幾場
class PhaseTrack extends Control:
	const W := 560.0
	const H := 64.0
	const LEFT := 96.0       # 左邊「第 N 場」的寬度
	var step := 0
	var fight := 0
	var _labels: Array[Label] = []
	var _fight_label := UiKit.label("", 20, UiKit.GOLD, 2)

	func _init() -> void:
		custom_minimum_size = Vector2(W + LEFT, H)
		size_flags_horizontal = Control.SIZE_SHRINK_CENTER
		mouse_filter = Control.MOUSE_FILTER_IGNORE
		_fight_label.position = Vector2(0, 10)
		_fight_label.size = Vector2(LEFT - 8, 28)
		_fight_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		add_child(_fight_label)
		for i in STEPS.size():
			var l := UiKit.label(STEPS[i], 16, Color(1, 1, 1, 0.6), 2)
			l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			l.size = Vector2(80, 22)
			l.position = Vector2(_x(i) - 40.0, 38)
			add_child(l)
			_labels.append(l)

	func _x(i: int) -> float:
		return LEFT + 40.0 + (W - 80.0) * i / (STEPS.size() - 1)

	func set_step(p_step: int, p_fight: int) -> void:
		var text := "第 %d 場" % maxi(p_fight, 1)
		if p_step == step and _fight_label.text == text:
			return
		step = p_step
		fight = p_fight
		_fight_label.text = text
		for i in _labels.size():
			_labels[i].add_theme_color_override(&"font_color", UiKit.GOLD if i == step else Color(1, 1, 1, 0.6))
		queue_redraw()

	func _draw() -> void:
		# 木頭底包住點與下面的名稱：原本只墊在點那一條，名稱底下是透明的，場景裡的遭遇卡會從字後面透出來（試玩 2026-11-26「菁英 ×6」蓋住「獎勵」）
		var r := Rect2(LEFT, 4, W, H - 2.0)
		draw_style_box(UiKit.wood_box(0.92), r)
		draw_line(Vector2(_x(0), 20), Vector2(_x(STEPS.size() - 1), 20), Color("5a4532"), 3.0)
		for i in STEPS.size():
			if i == step:
				draw_circle(Vector2(_x(i), 20), 10.0, UiKit.GOLD)
				draw_circle(Vector2(_x(i), 20), 4.0, Color("241a12"))
			else:
				draw_circle(Vector2(_x(i), 20), 5.0, Color("a08060") if i < step else Color("5a4532"))


# 疊起來的籌碼：count 枚，每疊 CHIP_STACK 枚、由下往上疊；slots = 總共的位置（沒有的畫成淡淡的空位）
class ChipStacks extends Control:
	const CW := 34.0     # 一枚的寬
	const CH := 7.0      # 一枚往上疊的高度
	var color: Color
	var count := 0
	var slots := 0

	func _init(p_color: Color) -> void:
		color = p_color
		mouse_filter = Control.MOUSE_FILTER_IGNORE

	func set_count(n: int, p_slots: int) -> void:
		if n == count and p_slots == slots:
			return
		count = n
		slots = p_slots
		var stacks := ceili(float(maxi(slots, 1)) / CHIP_STACK)
		custom_minimum_size = Vector2(stacks * (CW + 6.0) - 6.0, CH * CHIP_STACK + 14.0)
		queue_redraw()

	func _draw() -> void:
		for i in slots:
			var col := i / CHIP_STACK
			var row := i % CHIP_STACK
			var c := Vector2(col * (CW + 6.0) + CW / 2.0, size.y - 8.0 - row * CH)
			if i < count:
				_chip(c, color)
			else:
				_chip(c, Color(color, 0.18), false)

	func _chip(c: Vector2, col: Color, solid: bool = true) -> void:
		var side := PackedVector2Array()
		var top := PackedVector2Array()
		for k in 25:
			var a := TAU * k / 24.0
			top.append(c + Vector2(cos(a) * CW / 2.0, sin(a) * 5.0 - 3.0))
		for k in 13:
			var a := PI * k / 12.0
			side.append(c + Vector2(cos(a) * CW / 2.0, sin(a) * 5.0 + 1.0))
		for k in range(12, -1, -1):
			var a := PI * k / 12.0
			side.append(c + Vector2(cos(a) * CW / 2.0, sin(a) * 5.0 - 3.0))
		draw_colored_polygon(side, col.darkened(0.35))
		draw_colored_polygon(top, col)
		if solid:
			draw_polyline(top, col.darkened(0.5), 1.0)
			draw_arc(c + Vector2(0, -3), CW * 0.3, 0.0, TAU, 20, Color(1, 1, 1, 0.35), 1.5)


# 一枚籌碼：圓片（效果的圖示畫在上面）+ 旁邊的數字；滑鼠指著顯示完整說明（tip）
class Chip extends HBoxContainer:
	const DISC := 28.0
	var color: Color
	var icon: Texture2D

	func _init(text: String, p_icon: Texture2D, p_color: Color, tip: String) -> void:
		color = p_color
		icon = p_icon
		mouse_filter = Control.MOUSE_FILTER_PASS
		tooltip_text = tip
		add_theme_constant_override(&"separation", 4)
		var disc := Control.new()
		disc.custom_minimum_size = Vector2(DISC, DISC)
		disc.mouse_filter = Control.MOUSE_FILTER_IGNORE
		disc.draw.connect(func() -> void:
			disc.draw_circle(Vector2(14, 14), 13.0, color.darkened(0.45))
			disc.draw_circle(Vector2(14, 13), 12.0, color if icon == null else Color("f4ecd8"))
			if icon != null:
				disc.draw_texture_rect(icon, Rect2(3, 2, 22, 22), false)
			else:
				disc.draw_arc(Vector2(14, 13), 7.5, 0.0, TAU, 16, Color(1, 1, 1, 0.45), 1.5))
		add_child(disc)
		add_child(UiKit.label(text, 16, Color(1, 1, 1, 0.95), 2))


# 飛進右下的重擲券：紫色籌碼、中間寫 +N（跟右下的重擲券同一種顏色）
class FlyChip extends Control:
	const SIZE := Vector2(44, 44)
	var text := "+1"

	func _init() -> void:
		mouse_filter = Control.MOUSE_FILTER_IGNORE
		size = SIZE
		pivot_offset = SIZE / 2.0

	func _draw() -> void:
		var c := SIZE / 2.0
		draw_circle(c + Vector2(0, 2), SIZE.x / 2.0, TICKET_CHIP.darkened(0.45))
		draw_circle(c, SIZE.x / 2.0 - 1.0, TICKET_CHIP)
		draw_arc(c, SIZE.x / 2.0 - 7.0, 0.0, TAU, 24, Color(1, 1, 1, 0.45), 2.0)
		draw_string(get_theme_default_font(), Vector2(0, c.y + 7.0), text, HORIZONTAL_ALIGNMENT_CENTER, SIZE.x, 20, Color.WHITE)


# 右鍵卡上的冷卻：從上往下蓋一層暗色（剩下的比例），右上角一枚深色圓章寫剩幾秒
# （原本寫在正中間，跟技能名疊在一起看不清楚，試玩 2026-11-26）
class CdMask extends Control:
	const BADGE_R := 17.0
	var ratio := 0.0
	var left := 0.0

	func _init() -> void:
		mouse_filter = Control.MOUSE_FILTER_IGNORE

	func set_cd(p_left: float, p_ratio: float) -> void:
		if is_equal_approx(p_left, left) and is_equal_approx(p_ratio, ratio):
			return
		left = p_left
		ratio = clampf(p_ratio, 0.0, 1.0)
		queue_redraw()

	func _draw() -> void:
		if ratio <= 0.0:
			return
		draw_rect(Rect2(0, 0, size.x, size.y * ratio), Color(0.1, 0.07, 0.04, 0.4))
		var font := get_theme_default_font()
		var t := "%.1f" % (ceilf(left * 10.0) / 10.0) if left < 10.0 else str(ceili(left))   # 無條件進位：剩 0.04 秒不寫「0.0」
		var c := Vector2(size.x - BADGE_R - 4.0, BADGE_R + 4.0)
		draw_circle(c, BADGE_R, Color(0.1, 0.07, 0.04, 0.92))
		draw_arc(c, BADGE_R, 0.0, TAU, 32, UiKit.GOLD, 2.0, true)
		draw_string(font, Vector2(c.x - BADGE_R, c.y + 7.0), t, HORIZONTAL_ALIGNMENT_CENTER, BADGE_R * 2.0, 18, Color.WHITE)
