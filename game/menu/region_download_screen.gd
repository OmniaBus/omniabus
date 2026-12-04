extends MenuScreen
## Downloads a curated region from the world CDN (RegionDownload) without starting it: for a
## menu entry such as "Linz herunterladen" (push it on a MenuStack). Primary action
## "Herunterladen" / "Abbrechen", progress in the content, messages in the status line; back is
## blocked while the download runs. Starting a not yet downloaded region from the start place
## list downloads it behind the loading screen instead (Game.start_at).

signal installed(dir: String)

var region_id := "linz38"
var region_name := "Linz"
var download: RegionDownload
var _bar: ProgressBar
var _step: Label


func _build() -> void:
	title = "%s herunterladen" % region_name
	download = RegionDownload.new()
	add_child(download)
	download.progress.connect(func(text: String, f: float):
		_step.text = text
		_bar.value = f)
	var intro := Label.new()
	intro.text = "Die Region %s wird aus dem Internet geladen, geprüft und auf diesem Rechner gespeichert." % region_name
	intro.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	content.add_child(intro)
	_step = Label.new()
	_step.theme_type_variation = "MutedLabel"
	content.add_child(_step)
	_bar = ProgressBar.new()
	_bar.max_value = 1.0
	_bar.show_percentage = false
	content.add_child(_bar)
	_idle()


func can_go_back() -> bool:
	return not download.busy


func _idle() -> void:
	_bar.value = 0.0
	_step.text = ""
	set_back_enabled(true)
	if RegionDownload.region_available(region_id):
		set_status("%s ist bereits auf diesem Rechner." % region_name, "ok")
		set_primary("")
	else:
		set_primary("Herunterladen", start)


## Starts the download (the primary action).
func start() -> void:
	set_back_enabled(false)
	set_status("")
	set_primary("Abbrechen", download.cancel)
	var r: Dictionary = await download.install(region_id)
	if not is_inside_tree():
		return
	set_back_enabled(true)
	if r.ok:
		_bar.value = 1.0
		set_status("%s ist jetzt auf diesem Rechner." % region_name, "ok")
		set_primary("")
		installed.emit(r.dir)
		return
	_idle()
	if r.error == "abgebrochen":
		set_status("Download abgebrochen.", "warn")
	else:
		set_status("Download fehlgeschlagen: " + r.error, "error")
