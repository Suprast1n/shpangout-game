extends RefCounted
## Единое окно для проектов редактора и изображений-подложек.
static func create(mode: FileDialog.FileMode, filters: PackedStringArray) -> FileDialog:
	var dialog := FileDialog.new()
	dialog.access = FileDialog.ACCESS_FILESYSTEM
	dialog.file_mode = mode
	dialog.filters = filters
	dialog.transient = true
	# В headless и на других платформах остаётся окно Godot.
	dialog.use_native_dialog = OS.get_name() == "Windows" and DisplayServer.has_feature(DisplayServer.FEATURE_NATIVE_DIALOG_FILE)
	return dialog
