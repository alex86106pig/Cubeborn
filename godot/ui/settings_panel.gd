# 設定頁（2026-10-27）：畫面（陰影、光源開關）與音量（總音量、音樂、音效）；主選單首頁與暫停畫面的「設定」打開，返回或 Esc 關掉
# 值存在 user://settings.cfg（和靜音、看過的提示同一個檔）；只發 changed 訊號，套用到音效與畫面由 main.gd 做
# 光源與陰影開關是給內顯掉幀時用的，也是遊玩紀錄的對照組：效能依設定分開統計（ui/run_log.gd）
class_name SettingsPanel
extends ColorRect

signal changed(key: String, value: Variant)
signal closed   # 返回、Esc、選單被關掉（hud 把底下的選單叫回來）

const DEFAULTS := {"shadows": true, "lights": true, "ui_scale": 1.0, "master": 1.0, "music": 1.0, "sfx": 1.0, "merged_bag": false, "dice_mode": false, "dice_cup": true, "threat_marks": true}
const SECTION := {"shadows": "video", "lights": "video", "ui_scale": "video", "master": "audio", "music": "audio", "sfx": "audio", "merged_bag": "game", "dice_mode": "game", "dice_cup": "game", "threat_marks": "game"}
# 玩法的開關（測試用，兩種玩法交叉試玩後留一種）：下一局開始才生效（main.gd restart 讀）
# 背包合併（merged_bag）的開關拿掉了（YangHsu 2026-11-24：之後不會有背包模式），值還在、測試場的職業分頁照樣能換；
# 空出來的那列給骰子模式的擲法（dice_cup：開 = 骰盅、關 = 蓄力條；原本在擲骰畫面上的「擲法」按鈕，是偏好不是每場的決定）
const GAME_TOGGLES := {"dice_mode": "骰子模式（單機，下一局生效）", "dice_cup": "骰子模式用骰盅擲（關掉 = 蓄力條）", "threat_marks": "視野外出招的提示"}
# 介面大小的檔位（2026-10-27 使用者：先限制幾個檔位、用滑桿拉）：乘在視窗縮放上（專案是 canvas_items 縮放、以 1920×1080 為基準）
# 顯示的 100% 實際是 BASE_UI_SCALE 倍（2026-10-27 使用者：原本的 100% 角色畫面太滿，改拿 90% 當 100%）
const UI_SCALES: Array[float] = [0.8, 0.9, 1.0, 1.1]
const BASE_UI_SCALE := 0.9
const VOLUME_NAMES := {"master": "總音量", "music": "音樂", "sfx": "音效"}
const ROW_WIDTH := 640
const SWITCH_SIZE := Vector2(72, 38)          # 自己畫的開關（_custom_switch）
const SWITCH_ON := Color("3fa84f")
const SWITCH_OFF := UiKit.WOOD                # 關：木頭軌道、銅棕框、暗卡紙旋鈕（2026-11-26 桌遊風格）
const SWITCH_OFF_BORDER := UiKit.WOOD_EDGE
const SWITCH_OFF_KNOB := UiKit.PAPER_DOWN

static var _blank_icon: Texture2D   # 開關的透明占位圖示（_custom_switch）
var save_path := "user://settings.cfg"   # 測試與自動驗證設成 "" 就不讀寫檔案
var values := DEFAULTS.duplicate()
var back_button := UiKit.button("返回")
var toggles: Dictionary = {}   # "shadows" / "lights" → CheckButton
var sliders: Dictionary = {}   # "master" / "music" / "sfx" → HSlider
var _percent: Dictionary = {}  # 同上 → 百分比文字
var ui_scale_slider := HSlider.new()   # 介面大小：值是 UI_SCALES 的索引
var _ui_scale_label := UiKit.label("", UiKit.FONT_BODY)
var nav: MenuNav   # 鍵盤（試玩 2026-11-26：設定頁用鍵盤看不到選到哪一項）：W / S 換行、A / D 拉滑桿、F 切開關 / 按返回
var _rows: Array[Control] = []    # 照畫面由上往下：框框照這一行擺
var _acts: Array[Control] = []    # 同一行實際操作的控制項（開關、滑桿、返回）


func _init() -> void:
	color = UiKit.MENU_DIM
	set_anchors_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	visible = false
	var box := VBoxContainer.new()
	box.set_anchors_preset(Control.PRESET_FULL_RECT)
	box.alignment = BoxContainer.ALIGNMENT_CENTER
	box.add_theme_constant_override(&"separation", 14)
	box.add_child(_centered(UiKit.label("設定", UiKit.FONT_TITLE, Color.WHITE, 3)))
	# 每一行同寬：名稱靠左，開關 / 滑桿 + 百分比靠右，右邊對齊（2026-10-27 使用者：用原本的切換開關、靠右對齊、好點、字大）
	var rows := VBoxContainer.new()
	rows.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	rows.add_theme_constant_override(&"separation", 16)
	rows.add_child(_centered(UiKit.label("畫面", UiKit.FONT_HEADING, UiKit.GOLD, 2)))
	for key: String in ["shadows", "lights"]:
		var t := CheckButton.new()   # 文字在左、開關在右，整行都點得到
		t.text = "陰影" if key == "shadows" else "光源"
		t.add_theme_font_size_override(&"font_size", UiKit.FONT_BODY)
		t.custom_minimum_size = Vector2(ROW_WIDTH, 56)
		t.focus_mode = Control.FOCUS_NONE
		_custom_switch(t)
		t.toggled.connect(func(on: bool) -> void: set_value(key, on))
		toggles[key] = t
		rows.add_child(t)
		_add_row(t, t)
	ui_scale_slider.max_value = UI_SCALES.size() - 1
	ui_scale_slider.step = 1.0
	ui_scale_slider.tick_count = UI_SCALES.size()
	ui_scale_slider.ticks_on_borders = true
	ui_scale_slider.value_changed.connect(func(i: float) -> void: set_value("ui_scale", UI_SCALES[int(i)]))
	var scale_row := _slider_row("介面大小", ui_scale_slider, _ui_scale_label)
	rows.add_child(scale_row)
	_add_row(scale_row, ui_scale_slider)
	rows.add_child(_centered(UiKit.label("音量", UiKit.FONT_HEADING, UiKit.GOLD, 2)))
	for key: String in VOLUME_NAMES:
		var sl := HSlider.new()
		sl.max_value = 1.0
		sl.step = 0.05
		sl.value_changed.connect(func(v: float) -> void: set_value(key, v))
		var pct := UiKit.label("", UiKit.FONT_BODY)
		sliders[key] = sl
		_percent[key] = pct
		var vol_row := _slider_row(VOLUME_NAMES[key], sl, pct)
		rows.add_child(vol_row)
		_add_row(vol_row, sl)
	rows.add_child(_centered(UiKit.label("玩法（測試）", UiKit.FONT_HEADING, UiKit.GOLD, 2)))
	for key: String in GAME_TOGGLES:
		var t := CheckButton.new()
		t.text = GAME_TOGGLES[key]
		t.add_theme_font_size_override(&"font_size", UiKit.FONT_BODY)
		t.custom_minimum_size = Vector2(ROW_WIDTH, 56)
		t.focus_mode = Control.FOCUS_NONE
		_custom_switch(t)
		t.toggled.connect(func(on: bool) -> void: set_value(key, on))
		toggles[key] = t
		rows.add_child(t)
		_add_row(t, t)
	box.add_child(rows)
	box.add_child(_centered(UiKit.label("光源 = 精英怪、稀有武器、出口的光；內顯畫面卡頓時可以關掉陰影或光源試試", UiKit.FONT_NOTE, Color(1, 1, 1, 0.7), 1)))
	back_button.pressed.connect(close)
	box.add_child(back_button)
	_add_row(back_button, back_button)
	add_child(box)
	nav = MenuNav.new(self)
	_refresh()


func _add_row(row: Control, act: Control) -> void:
	_rows.append(row)
	_acts.append(act)


func _process(_dt: float) -> void:
	if visible:
		nav.refresh(_rows)
	else:
		nav.hide()


# 開著時 Esc 只關設定頁（不要同時切換暫停）
func _input(event: InputEvent) -> void:
	if visible and event.is_action_pressed(&"pause"):
		close()
		get_viewport().set_input_as_handled()
		return
	if visible and handle_key(event):
		get_viewport().set_input_as_handled()


# 鍵盤：W / S 換行，A / D 拉滑桿（一格 step），F 切開關、按返回；處理了回傳 true
func handle_key(event: InputEvent) -> bool:
	if MenuNav.typing(get_viewport()):
		return false
	var dir := MenuNav.dir_of(event)
	if dir.y != 0:
		nav.sel = MenuNav.step(_rows, nav.sel, dir)
		nav.refresh(_rows)
		return true
	nav.sel = MenuNav.step(_rows, nav.sel, Vector2i.ZERO)
	if nav.sel < 0:
		return false
	var act := _acts[nav.sel]
	if dir.x != 0:
		if act is Slider:
			var sl := act as Slider
			sl.value = clampf(sl.value + maxf(sl.step, 0.05) * dir.x, sl.min_value, sl.max_value)   # 發 value_changed → set_value
		return true
	if MenuNav.is_confirm(event):
		if act is CheckButton:
			(act as CheckButton).button_pressed = not (act as CheckButton).button_pressed   # 發 toggled → set_value
		elif act is BaseButton:
			(act as BaseButton).pressed.emit()
		return true
	return false


func close() -> void:
	if visible:
		hide()
		closed.emit()


func load_file() -> void:
	var cfg := ConfigFile.new()
	if save_path != "" and cfg.load(save_path) == OK:
		for key: String in DEFAULTS:
			values[key] = cfg.get_value(SECTION[key], key, DEFAULTS[key])
	_refresh()


# 改一個值：發 changed、存檔；save = false 用在啟動參數蓋掉（--shadows=0 / --lights=0，量效能用，不記住）
func set_value(key: String, value: Variant, save := true) -> void:
	if values[key] == value:
		return
	values[key] = value
	_refresh()
	changed.emit(key, value)
	if save and save_path != "":
		var cfg := ConfigFile.new()
		cfg.load(save_path)
		cfg.set_value(SECTION[key], key, value)
		cfg.save(save_path)


# 遊玩紀錄用的設定摘要：「陰影開・光源開」
func video_text() -> String:
	return "陰影%s・光源%s" % ["開" if values.shadows else "關", "開" if values.lights else "關"]


func _refresh() -> void:
	for key: String in toggles:
		toggles[key].set_pressed_no_signal(values[key])
		toggles[key].queue_redraw()   # 沒發 toggled，開關圖要自己重畫
	for key: String in sliders:
		sliders[key].set_value_no_signal(values[key])
		_percent[key].text = "%d%%" % roundi(values[key] * 100.0)
	ui_scale_slider.set_value_no_signal(scale_index(values.ui_scale))
	_ui_scale_label.text = "%d%%" % roundi(values.ui_scale * 100.0)


# 最接近的檔位（設定檔裡的值不在檔位上時）
static func scale_index(scale: float) -> int:
	var best := 0
	for i in UI_SCALES.size():
		if absf(UI_SCALES[i] - scale) < absf(UI_SCALES[best] - scale):
			best = i
	return best


# 一行：名稱靠左、滑桿 + 百分比靠右
static func _slider_row(title: String, sl: HSlider, tail: Label) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.custom_minimum_size = Vector2(ROW_WIDTH, 56)
	row.add_theme_constant_override(&"separation", 20)
	var name_label := UiKit.label(title, UiKit.FONT_BODY)
	name_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	sl.custom_minimum_size = Vector2(380, 56)
	sl.focus_mode = Control.FOCUS_NONE
	UiKit.style_slider(sl)
	tail.custom_minimum_size.x = 84
	tail.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	for c: Control in [name_label, sl, tail]:
		c.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		row.add_child(c)
	return row


# 開關自己畫（2026-10-27 使用者：預設圖示放大後描邊很醜）：圖示換成同尺寸的透明圖占位，CheckButton 畫完後在右邊畫圓角軌道 + 圓形旋鈕
# 開：綠色軌道、白旋鈕在右；關：暗底 + 淺色框、灰旋鈕在左
static func _custom_switch(t: CheckButton) -> void:
	if _blank_icon == null:
		_blank_icon = ImageTexture.create_from_image(Image.create(int(SWITCH_SIZE.x), int(SWITCH_SIZE.y), false, Image.FORMAT_RGBA8))
	for icon: StringName in [&"checked", &"unchecked"]:
		t.add_theme_icon_override(icon, _blank_icon)
	t.draw.connect(func() -> void:
		var on := t.button_pressed
		var margin := t.get_theme_stylebox(&"normal").get_margin(SIDE_RIGHT)
		var rect := Rect2(Vector2(t.size.x - margin - SWITCH_SIZE.x, (t.size.y - SWITCH_SIZE.y) * 0.5), SWITCH_SIZE)
		var track := StyleBoxFlat.new()
		track.set_corner_radius_all(int(SWITCH_SIZE.y / 2))
		track.anti_aliasing = true
		track.bg_color = SWITCH_ON if on else SWITCH_OFF
		if not on:
			track.set_border_width_all(2)
			track.border_color = SWITCH_OFF_BORDER
		t.draw_style_box(track, rect)
		var r := SWITCH_SIZE.y * 0.5 - 5.0
		var cx := rect.end.x - SWITCH_SIZE.y * 0.5 if on else rect.position.x + SWITCH_SIZE.y * 0.5
		t.draw_circle(Vector2(cx, rect.get_center().y), r, Color.WHITE if on else SWITCH_OFF_KNOB, true, -1.0, true))
	t.toggled.connect(func(_on: bool) -> void: t.queue_redraw())


static func _centered(l: Label) -> Label:
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	return l
