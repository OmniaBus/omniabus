class_name ModResolver
## Dependency resolution for installs from the mod index (ADR 0015, section 8): one version per
## package id — the installed one if it satisfies every requirement, else the highest index
## version that is not withdrawn, not yanked, not a pre-release (unless opted in), fits the game
## version and a package format this game reads; backtracking over the candidates. Conflicts,
## missing packages and dependency cycles are refused with the requirement chain, never forced.

const MAX_STEPS := 20000  # candidate tries before giving up (pathological indexes)


## index_packages: ModIndex `packages`. root_id / root_version: what the player picked.
## installed: id -> {"version": String, "bundled": bool, "dependencies": {id: requirement}}
## (bundled packages ship with the game and cannot be replaced).
## Returns {"plan": [{id, version, action: "install" | "update" | "keep"}] with dependencies
## before the packages that need them, or "error": String}.
static func resolve(index_packages: Dictionary, root_id: String, root_version: String,
		installed: Dictionary, allow_prerelease := false, game_version := "") -> Dictionary:
	var r := _Run.new()
	r.index = index_packages
	r.installed = installed
	r.allow_pre = allow_prerelease
	r.game = game_version if not game_version.is_empty() else BusPackage.get_game_version()
	r.root_id = root_id
	r.root_version = root_version
	# Installed packages keep needing what they need: an update must not break them.
	var reqs := {root_id: [["=" + root_version, ""]]}
	for other in installed:
		if other == root_id or installed[other].get("broken", false):
			continue
		var deps: Dictionary = installed[other].get("dependencies", {})
		for dep in deps:
			if not reqs.has(dep):
				reqs[dep] = []
			reqs[dep].append([deps[dep], "%s %s (installiert)" % [other, installed[other].version]])
	var chosen := {}
	if not r.solve(chosen, [root_id], reqs):
		return { "error": r.error if not r.error.is_empty() else "keine passende Kombination gefunden" }
	var order := _order(chosen, r)
	if order.has("error"):
		return order
	var plan := []
	for id in order.ids:
		var have: Dictionary = installed.get(id, {})
		var action := "install"
		if not have.is_empty():
			action = "keep" if have.version == chosen[id] and not have.get("broken", false) else "update"
		plan.append({ "id": id, "version": chosen[id], "action": action })
	return { "plan": plan }


## True if this game can use the index version entry `e`: a type and package format it reads and
## a matching game_version requirement.
static func compatible(e: Dictionary, game_version := "") -> bool:
	if e.get("type", "") != "vehicle" or e.get("kind", "") != "bus" or not BusPackage.is_format_supported(e.format_version):
		return false
	var game := game_version if not game_version.is_empty() else BusPackage.get_game_version()
	return e.get("game_version", "").is_empty() or BusPackage.version_matches(e.game_version, game)


## Topological order (dependencies first); a cycle is an error.
static func _order(chosen: Dictionary, r: _Run) -> Dictionary:
	var state := {}  # id -> 1 visiting, 2 done
	var ids := []
	var stack := []
	var visit := func(id: String, visit_ref: Callable) -> String:
		if state.get(id, 0) == 2:
			return ""
		if state.get(id, 0) == 1:
			var cycle: Array = stack.slice(stack.find(id)) + [id]
			return "Abhängigkeitszyklus: " + " → ".join(cycle)
		state[id] = 1
		stack.append(id)
		var deps: Dictionary = r.dependencies_of(id, chosen[id])
		var keys := deps.keys()
		keys.sort()
		for dep in keys:
			var problem: String = visit_ref.call(dep, visit_ref)
			if not problem.is_empty():
				return problem
		stack.pop_back()
		state[id] = 2
		ids.append(id)
		return ""
	var roots := chosen.keys()
	roots.sort()
	for id in roots:
		var problem: String = visit.call(id, visit)
		if not problem.is_empty():
			return { "error": problem }
	return { "ids": ids }


class _Run:
	var index: Dictionary
	var installed: Dictionary
	var allow_pre: bool
	var game: String
	var root_id: String
	var root_version: String
	var steps := 0
	var error := ""

	## Requirements are [requirement, required_by] pairs ("" = the player's choice).
	func solve(chosen: Dictionary, queue: Array, reqs: Dictionary) -> bool:
		var open := queue.filter(func(id): return not chosen.has(id))
		if open.is_empty():
			return true
		var id: String = open[0]
		var rest := open.slice(1)
		var candidates := _candidates(id, reqs.get(id, []))
		for version in candidates:
			steps += 1
			if steps > MAX_STEPS:
				error = "zu viele Möglichkeiten, die Abhängigkeiten aufzulösen"
				return false
			var deps := dependencies_of(id, version)
			var clash := ""
			for dep in deps:
				if chosen.has(dep) and not BusPackage.version_matches(deps[dep], chosen[dep]):
					clash = "%s %s braucht %s %s, gewählt ist aber %s %s" % [id, version, dep, deps[dep], dep, chosen[dep]]
					break
			if not clash.is_empty():
				error = clash
				continue
			var next_chosen := chosen.duplicate()
			next_chosen[id] = version
			var next_reqs := reqs.duplicate(true)
			var next_queue := rest.duplicate()
			for dep in deps:
				if not next_reqs.has(dep):
					next_reqs[dep] = []
				next_reqs[dep].append([deps[dep], "%s %s" % [id, version]])
				if not next_chosen.has(dep) and dep not in next_queue:
					next_queue.append(dep)
			if solve(next_chosen, next_queue, next_reqs):
				chosen.merge(next_chosen, true)
				return true
		if candidates.is_empty() and error.is_empty():
			error = _why_none(id, reqs.get(id, []))
		return false

	## Versions of `id` to try, best first.
	func _candidates(id: String, reqs: Array) -> Array:
		var have: Dictionary = installed.get(id, {})
		var out := []
		var withdrawn: bool = not have.get("disabled", "").is_empty() \
				or index.get(id, {}).get("versions", {}).get(have.get("version", ""), {}).get("withdrawn", false)
		if not have.is_empty() and not withdrawn and not have.get("broken", false) and _satisfies(have.version, reqs):
			out.append(have.version)
		if have.get("bundled", false):
			return out  # ships with the game: nothing else can be installed
		var versions: Dictionary = index.get(id, {}).get("versions", {})
		var list := versions.keys().filter(func(v): return v not in out and _usable(id, v, versions[v], reqs))
		list.sort_custom(func(a, b): return BusPackage.compare_versions(a, b) > 0)
		out.append_array(list)
		return out

	func _usable(id: String, version: String, e: Dictionary, reqs: Array) -> bool:
		if e.get("withdrawn", false) or not _satisfies(version, reqs):
			return false
		var picked := id == root_id and version == root_version
		if e.get("yanked", false) and not picked:
			return false
		if "-" in version and not allow_pre and not picked and not reqs.any(func(q): return "-" in q[0]):
			return false
		return ModResolver.compatible(e, game)

	func _satisfies(version: String, reqs: Array) -> bool:
		for q in reqs:
			if not BusPackage.version_matches(q[0], version):
				return false
		return true

	func dependencies_of(id: String, version: String) -> Dictionary:
		var have: Dictionary = installed.get(id, {})
		if not have.is_empty() and have.version == version and have.has("dependencies"):
			return have.dependencies
		return index.get(id, {}).get("versions", {}).get(version, {}).get("dependencies", {})

	func _why_none(id: String, reqs: Array) -> String:
		var chain := ", ".join(reqs.filter(func(q): return q[1] != "").map(func(q): return "%s (von %s)" % [q[0], q[1]]))
		var suffix := " — benötigt: " + chain if not chain.is_empty() else ""
		var have: Dictionary = installed.get(id, {})
		if have.get("bundled", false):
			return "%s ist im Spiel enthalten (Version %s) und passt nicht%s" % [id, have.version, suffix]
		if not index.has(id):
			return "%s ist nicht im Index%s" % [id, suffix]
		var versions: Dictionary = index[id].versions
		if id == root_id and versions.has(root_version):
			var e: Dictionary = versions[root_version]
			if e.get("withdrawn", false):
				return "%s %s wurde zurückgezogen: %s" % [id, root_version, ModText.plain(e.withdrawn_reason, 500)]
			if not ModResolver.compatible(e, game):
				return "%s %s passt nicht zu dieser Spielversion (%s)" % [id, root_version, game]
		return "keine passende Version von %s%s" % [id, suffix]
