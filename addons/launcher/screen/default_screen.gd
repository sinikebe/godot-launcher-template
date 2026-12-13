extends Control
## The launcher's default screen. Everything on it comes from [LauncherConfig]: its
## Identity, Background, Layout, Buttons and Theme groups.
##
## The launcher drives it as it would any screen: it finds the parts it fills and
## connects by name -- %PlayButton, %UpdateButton, %Dialog and the rest, nodes marked
## Access as Unique Name -- and leaves everything else here to this script. See
## launcher.gd, _take_parts().

## The theme type variations that style this screen's text and the default dialog's:
## the title, the tagline, the bar's status and buttons, the version stamp, and the
## dialog's title and body. Defined in launcher_theme.tres; see _with_look_variations().
const LOOK_VARIATIONS: PackedStringArray = [
	"LauncherTitle", "LauncherTagline", "LauncherStatus", "LauncherBarButton",
	"LauncherVersion", "OverlayTitle", "OverlayBody"]

var _config: LauncherConfig
## The launcher showing this screen, once it has connected the parts.
var _launcher: Node = null
var _menu_box: BoxContainer
## Guards the re-entrancy between _apply_layout() and minimum_size_changed.
var _laying_out := false

@onready var _bg_color: ColorRect = %BackgroundColor
@onready var _bg_texture: TextureRect = %BackgroundTexture
@onready var _bg_shader: ColorRect = %BackgroundShader
@onready var _bg_dim: ColorRect = %BackgroundDim

@onready var _title_block: VBoxContainer = %TitleBlock
@onready var _title: Label = %Title
@onready var _tagline: Label = %Tagline

@onready var _menu_block: VBoxContainer = %MenuBlock
@onready var _bottom_stack: VBoxContainer = %BottomStack


## Built when the launcher adds the screen: after the game's own hooks have run, so
## whatever they set up, such as a language, is in force here.
func _ready() -> void:
	_config = BuildInfo.config
	if _config.theme_override != null:
		theme = _with_look_variations(_config.theme_override, theme)

	_apply_identity()
	_apply_background()
	_build_menu()
	_apply_layout()
	_apply_layout.call_deferred()
	# Placement depends on the bar's height as well as on the screen's: a status
	# that wraps onto a second line makes the bar taller. See _keep_above_bar().
	resized.connect(_apply_layout)
	_bottom_stack.resized.connect(_apply_layout)


## [param override] with each of [constant LOOK_VARIATIONS] it does not define taken
## from [param own], the theme this scene was saved with. A game's theme made before
## these variations existed keeps the look it had, when the colours and sizes were
## fixed on the nodes. One that defines a variation styles that text its own way.
## The game's resource itself is left as it is.
static func _with_look_variations(override: Theme, own: Theme) -> Theme:
	if own == null:
		return override
	var merged: Theme = null
	for variation in LOOK_VARIATIONS:
		var base := String(own.get_type_variation_base(variation))
		if variation in override.get_type_list() or base.is_empty():
			continue
		if merged == null:
			merged = override.duplicate()
		merged.set_type_variation(variation, base)
		for data_type in Theme.DATA_TYPE_MAX:
			for item in own.get_theme_item_list(data_type, variation):
				merged.set_theme_item(data_type, item, variation, own.get_theme_item(data_type, item, variation))
	return merged if merged != null else override


## Called by the launcher once it has connected the parts.
func _launcher_ready(launcher: Node) -> void:
	_launcher = launcher


## The title and the menu translate themselves. The tagline is filled with tr()
## instead, so its placeholders can be filled after translating, and nothing else
## would ever refill it.
func _notification(what: int) -> void:
	if what == NOTIFICATION_TRANSLATION_CHANGED and is_node_ready():
		_apply_identity()


func _apply_identity() -> void:
	_title.text = _config.game_title
	var tagline := _resolved_tagline()
	_tagline.text = tagline
	_tagline.visible = not tagline.is_empty()


## The tagline translated as written, then its placeholders filled -- the same
## result as LauncherConfig.resolved_tagline() on a current binary. Done here
## because that method runs at the installed binary's version, and one built
## before launcher 2.3.0 fills the placeholders without translating at all.
func _resolved_tagline() -> String:
	if _config.tagline.is_empty():
		return ""
	return tr(_config.tagline) \
		.replace("{build}", str(BuildInfo.content_version)) \
		.replace("{version}", BuildInfo.version_name)


func _apply_background() -> void:
	_bg_color.color = _config.background_color

	# A texture wins over the shader: an explicit image is always the more
	# deliberate choice than the bundled default.
	if _config.background_texture != null:
		_bg_texture.texture = _config.background_texture
		_bg_texture.stretch_mode = _stretch_mode_for(_config.background_stretch)
		_bg_texture.show()
		_bg_shader.hide()
	elif _config.background_shader != null:
		var material := ShaderMaterial.new()
		material.shader = _config.background_shader
		_bg_shader.material = material
		_bg_shader.show()
		_bg_texture.hide()
	else:
		_bg_texture.hide()
		_bg_shader.hide()

	_bg_dim.color = Color(0, 0, 0, _config.background_dim)
	_bg_dim.visible = _config.background_dim > 0.0


func _stretch_mode_for(index: int) -> int:
	match index:
		0: return TextureRect.STRETCH_SCALE
		1: return TextureRect.STRETCH_TILE
		2: return TextureRect.STRETCH_KEEP_CENTERED
		4: return TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		_: return TextureRect.STRETCH_KEEP_ASPECT_COVERED


# ---------------------------------------------------------------------------
# Menu
# ---------------------------------------------------------------------------

## Play and Quit are the launcher's parts, %PlayButton and %QuitButton: it connects
## them. The extra buttons are this screen's own, and say they were pressed through
## the launcher's custom_button_pressed.
func _build_menu() -> void:
	_menu_box = VBoxContainer.new() if _config.menu_orientation == 0 else HBoxContainer.new()
	_menu_box.add_theme_constant_override("separation", _config.menu_separation)
	if _config.menu_orientation == 0:
		_menu_box.custom_minimum_size.x = _config.menu_width
	# MenuBlock is a container so it reports the button box's minimum size and
	# lays it out; anchoring it with PRESET_MODE_MINSIZE then has a real size to
	# work from, which a bare Control would not have provided.
	_menu_block.add_child(_menu_box)
	_menu_block.minimum_size_changed.connect(_apply_layout)

	if _config.show_play:
		_add_part(_add_button(_config.play_text), "PlayButton")
	for label in _config.extra_buttons:
		var text := str(label)
		if text.is_empty():
			continue
		_add_button(text).pressed.connect(func() -> void:
			if _launcher != null:
				_launcher.emit_signal("custom_button_pressed", text))
	if _config.show_quit:
		_add_part(_add_button(_config.quit_text), "QuitButton")


func _add_button(text: String) -> Button:
	var button := Button.new()
	button.text = text
	_menu_box.add_child(button)
	return button


## Names [param node] as the launcher's part [param part_name], which it finds by
## that name among the nodes marked Access as Unique Name.
func _add_part(node: Node, part_name: String) -> void:
	node.name = part_name
	node.owner = self
	node.unique_name_in_owner = true


## Positions the title and menu blocks from the config's alignment settings.
##
## Anchors rather than containers, so the two blocks can be placed independently
## anywhere on screen and still follow a resize.
func _apply_layout() -> void:
	if _laying_out:
		return
	_laying_out = true

	var margin := float(_config.edge_margin)
	_title_block.set_anchors_and_offsets_preset(
		_preset_for(_config.title_h_align, _config.title_v_align),
		Control.PRESET_MODE_MINSIZE, int(margin))
	_menu_block.set_anchors_and_offsets_preset(
		_preset_for(_config.menu_h_align, _config.menu_v_align),
		Control.PRESET_MODE_MINSIZE, int(margin))

	_title.horizontal_alignment = _text_align_for(_config.title_h_align)
	_tagline.horizontal_alignment = _text_align_for(_config.title_h_align)

	_bottom_stack.offset_left = margin
	_bottom_stack.offset_right = -margin
	_bottom_stack.offset_bottom = -margin
	_keep_above_bar(_menu_block, margin)
	_keep_above_bar(_title_block, margin)

	_laying_out = false


## Moves [param block] up, out of the update bar's way, where its placement would
## reach into the bar: on a small screen, or once the bar's status wraps onto a second
## line (#126). It keeps the menu's spacing clear of the bar, and stays edge_margin
## from the top. A block already clear of the bar does not move.
func _keep_above_bar(block: Control, margin: float) -> void:
	if not _bottom_stack.visible:
		return
	var limit := _bottom_stack.get_rect().position.y - float(_config.menu_separation)
	var rect := block.get_rect()
	var shift := minf(rect.end.y - limit, rect.position.y - margin)
	if shift > 0.0:
		block.offset_top -= shift
		block.offset_bottom -= shift


func _preset_for(h_align: int, v_align: int) -> Control.LayoutPreset:
	match [h_align, v_align]:
		[0, 0]: return Control.PRESET_TOP_LEFT
		[1, 0]: return Control.PRESET_CENTER_TOP
		[2, 0]: return Control.PRESET_TOP_RIGHT
		[0, 1]: return Control.PRESET_CENTER_LEFT
		[2, 1]: return Control.PRESET_CENTER_RIGHT
		[0, 2]: return Control.PRESET_BOTTOM_LEFT
		[1, 2]: return Control.PRESET_CENTER_BOTTOM
		[2, 2]: return Control.PRESET_BOTTOM_RIGHT
		_: return Control.PRESET_CENTER


func _text_align_for(h_align: int) -> HorizontalAlignment:
	match h_align:
		1: return HORIZONTAL_ALIGNMENT_CENTER
		2: return HORIZONTAL_ALIGNMENT_RIGHT
		_: return HORIZONTAL_ALIGNMENT_LEFT
