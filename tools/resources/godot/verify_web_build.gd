extends SceneTree

const MUSIC_FIELDS := [
	"music",
	"battleMusic",
	"titleMusic",
	"worldMusic",
	"victoryMusic",
	"defeatMusic",
]


func _initialize() -> void:
	var identity: Variant = JSON.parse_string(
		FileAccess.get_file_as_string("res://content/build_info.json")
	)
	var args := OS.get_cmdline_user_args()
	if (
		not identity is Dictionary
		or args.size() not in [1, 2]
		or identity.get("buildId") != args[0]
		or (args.size() == 2 and args[1] != "--compressed-catalog")
	):
		push_error("Exported PCK build identity mismatch")
		quit(1)
		return
	if args.size() == 2:
		var catalog_path := "res://content/chapter_1/generated/library/catalog.json"
		if FileAccess.file_exists(catalog_path) or not FileAccess.file_exists(catalog_path + ".gz"):
			push_error("Exported PCK must contain the compressed catalog only")
			quit(1)
			return
		var document: GDScript = load("res://app/catalog/json_document.gd")
		if document == null:
			push_error("Exported PCK cannot load the compressed catalog reader")
			quit(1)
			return
		var catalog: Variant = document.read(catalog_path)
		if not _valid_catalog(catalog) or not _valid_chapter_assets():
			push_error("Exported PCK compressed catalog or chapter assets are invalid")
			quit(1)
			return
	print("PASS PCK build " + identity["buildId"])
	quit()


func _valid_catalog(catalog: Variant) -> bool:
	if not catalog is Dictionary or not catalog.get("profiles") is Dictionary:
		return false
	if catalog.has("schemaVersion"):
		var version := int(catalog["schemaVersion"])
		if version not in [1, 2]:
			return false
		if version == 2 and not catalog.get("archetypes") is Dictionary:
			return false
	return true


func _valid_chapter_assets() -> bool:
	var chapter_path := "res://content/chapter_1/chapter.json"
	if not FileAccess.file_exists(chapter_path):
		return true
	var chapter: Variant = JSON.parse_string(FileAccess.get_file_as_string(chapter_path))
	if not chapter is Dictionary:
		return false
	var atlas_path: Variant = chapter.get("atlas")
	if atlas_path is String and not atlas_path.is_empty():
		if not FileAccess.file_exists(atlas_path):
			return false
		var manifest: Variant = JSON.parse_string(FileAccess.get_file_as_string(atlas_path))
		if not manifest is Dictionary or not manifest.get("textures") is Dictionary:
			return false
		var schema := int(manifest.get("schemaVersion", 0))
		if schema not in [1, 2] or (schema == 2 and not manifest.get("atlases") is Dictionary):
			return false
	for field: String in MUSIC_FIELDS:
		var music_path: Variant = chapter.get(field)
		if music_path is String and not music_path.is_empty():
			if not ResourceLoader.exists(music_path):
				return false
	return true
