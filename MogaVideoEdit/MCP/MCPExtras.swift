import AppKit

/// MOGA: las opciones de la ventana y los menús que faltaban en el MCP.
@MainActor
extension MCPTools {
    static var extraDefinitions: [[String: Any]] {
        func t(_ name: String, _ title: String, _ d: String, _ props: [String: Any] = [:], required: [String] = [], readOnly: Bool = false) -> [String: Any] {
            ["name": name, "title": title, "description": d,
             "inputSchema": ["type": "object", "properties": props, "required": required] as [String: Any],
             "annotations": ["readOnlyHint": readOnly, "destructiveHint": false, "openWorldHint": false]]
        }
        func s(_ d: String) -> [String: Any] { ["type": "string", "description": d] }
        func n(_ d: String) -> [String: Any] { ["type": "number", "description": d] }
        func b(_ d: String) -> [String: Any] { ["type": "boolean", "description": d] }
        func a(_ d: String) -> [String: Any] { ["type": "array", "items": ["type": "string"], "description": d] }
        return [
            t("color_match", "AI Color Match", "Sets the Color of video and photo clips (exposure, contrast, saturation, temperature, tint and the shadows/midtones/highlights wheels) so they look like a reference: another clip, a library item or a picture file. Measured on a frame of each, on this machine. One undo step. Give one of reference_clip_id, reference_asset_id or reference_path.",
              ["clip_ids": a("The clips to change."), "reference_clip_id": s("A timeline clip to look like, as it shows now (its grade included)."),
               "reference_asset_id": s("A library item to look like."), "reference_path": s("A picture file to look like."),
               "reference_time": n("Which frame of the reference: timeline seconds for a clip, seconds into the file for a library item (default: the middle)."),
               "strength": n("0...1, how far to go (default 1)."),
               "sliders": b("true: only set the Color sliders and wheels (editable, but a rougher match). Default false: remap the clip's colors tone by tone to the reference's, stored as a look (.cube) that replaces the clip's look.")], required: ["clip_ids"]),
            t("add_primitive", "Add 3D primitive", "Adds a real 3D solid (cube, sphere, cylinder, cone, torus, capsule or pyramid) to the library and, by default, to the timeline as a 3D layer. It is lit by the scene, casts and receives shadows and reflects the studio environment; shape it with set_transform (pos_z, rot_x/y, scale, mat_metal, mat_rough).",
              ["shape": ["type": "string", "enum": ["cube", "sphere", "cylinder", "cone", "torus", "capsule", "pyramid"]], "color": s("Hex colour, e.g. D63A2F (default light grey)."),
               "start": n("Seconds (default: the end of the track)."), "duration": n("Seconds (default 5)."), "track": s("V1, V2… (default V1)."),
               "add_to_timeline": b("false: only add it to the library (default true).")], required: ["shape"]),
            t("motion_sequence", "Sequence layers", "Deathcore Motion Tools: spreads the clips in time. down = top layer first, up = bottom first, random, chain = each starts where the previous ends. Groups of `step` clips start `offset` frames apart. One undo step. Refused if a clip would land on another one of its track.",
              ["clip_ids": a("The clips to spread (at least 2)."), "action": ["type": "string", "enum": MotionTools.SequenceAction.allCases.map(\.rawValue)],
               "offset": n("Frames between groups (default 5)."), "step": n("Clips per group (default 1).")], required: ["clip_ids", "action"]),
            t("motion_keys", "Keyframe operations", "Deathcore Motion Tools, over ALL keyframes of the clips: curve (linear, hold, ease, ease_in, ease_out, back, elastic, bounce), snap to the nearest frame, clone / clone_reverse the animation starting at `at` (default: the clip's start), bezier = ease with `in` / `out` influence in %, cycle / pingpong / offset / continue = repeat the animation until the end of the clip.",
              ["clip_ids": a("The clips to change."), "action": ["type": "string", "enum": MotionTools.KeyAction.allCases.map(\.rawValue)],
               "in": n("Incoming influence 1...100 (bezier)."), "out": n("Outgoing influence 1...100 (bezier)."), "at": n("Timeline seconds (clone, clone_reverse).")], required: ["clip_ids", "action"]),
            t("motion_anchor", "Anchor point", "Deathcore Motion Tools: moves the pivot of Scale and Rotation without moving the picture (the position is compensated). x, y in layer units: -1 left/top edge, 0 centre, 1 right/bottom edge. Refused for clips with an animated zoom, X/Y move or position/scale/rotation keyframes.",
              ["clip_ids": a("The clips to change."), "x": n("-1...1"), "y": n("-1...1")], required: ["clip_ids", "x", "y"]),
            t("motion_depth", "Depth and 3D", "Deathcore Motion Tools: distribute = spreads the clips along Z by layer order (top = 0, each next `step` px further back, and turns them 3D); toggle_3d = flips each clip's 3D layer; reset_rotation = zeroes X/Y/Z rotation.",
              ["clip_ids": a("The clips to change."), "action": ["type": "string", "enum": MotionTools.DepthAction.allCases.map(\.rawValue)],
               "step": n("Z step in pixels (default 200).")], required: ["clip_ids", "action"]),
            t("remove_track", "Remove track", "Removes a track and the clips on it (undo brings them back). The last video or audio track stays.",
              ["track": s("V1, V2… or A1, A2…")], required: ["track"]),
            t("even_out_levels", "Even out audio levels", "Sets each audio clip's gain so they all play at the same typical level (-20 dB), measured from the waveform.",
              ["clip_ids": a("Audio clips; empty or left out: every audio clip."), "match_output": b("Meet at the middle of where they play now, counting track gain.")]),
            t("close_gaps", "Close gaps", "Closes the empty stretches on tracks. With `at`, only the gap at that time on one track.",
              ["tracks": a("V1, A1…; left out: all tracks."), "at": n("A time inside the gap, in seconds (needs exactly one track).")]),
            t("ripple_trim", "Ripple trim to time", "Cuts away the start or end of the clips under a time (default: the playhead) up to that time, and closes the hole.",
              ["side": ["type": "string", "enum": ["start", "end"]], "time": n("Seconds.")], required: ["side"]),
            t("copy_properties", "Copy properties", "Copies one clip's settings onto others (Paste Properties): transform, mask, fades, grade, level… `grade` copies only the colour.",
              ["from_clip_id": s("The clip to copy."), "to_clip_ids": a("The clips to change."), "only": ["type": "string", "enum": ["all", "grade"]]],
              required: ["from_clip_id", "to_clip_ids"]),
            t("remove_media", "Remove media", "Takes items or folders out of the library (files stay on disk). If clips use them, remove_clips must be true.",
              ["asset_ids": a("Library item ids."), "folders": a("Linked folder paths."), "remove_clips": b("Delete the timeline clips that use them too.")]),
            t("reload_media", "Reload media", "Reads files again from disk after they changed.", ["asset_ids": a("Library item ids."), "folders": a("Linked folder paths.")]),
            t("relink_media", "Relink media", "Points a missing library item, or a moved linked folder, at where it is now.",
              ["asset_id": s("The library item."), "folder": s("Or: the linked folder's old path."), "path": s("The new file or folder (absolute).")], required: ["path"]),
            t("export_lottie", "Export Lottie", "Writes the composition as a Lottie .json. Reports what Lottie couldn't express. Never overwrites.",
              ["path": s("Absolute .json path (default: ~/Movies/<name>.json).")]),
            t("list_shortcuts", "List shortcuts", "Every action that can have a keyboard shortcut, with its current one.", readOnly: true),
            t("set_shortcut", "Set shortcut", "Changes a keyboard shortcut. Give action and key (plus modifiers), or reset/clear it; reset_all restores every default.",
              ["action": s("An id from list_shortcuts."), "key": s("A character, or space, delete, forwardDelete, left, right, up, down, home, end, return, tab, pageUp, pageDown."),
               "command": b("⌘"), "shift": b("⇧"), "option": b("⌥"), "control": b("⌃"),
               "reset": b("Back to the default."), "clear": b("No shortcut."), "reset_all": b("Restore every default.")]),
        ]
    }

    static func callExtra(_ name: String, _ args: [String: Any], model: EditorModel, draft: MCPDraft?) async throws -> [[String: Any]]? {
        func json(_ v: Any) -> [[String: Any]] {
            let d = (try? JSONSerialization.data(withJSONObject: v, options: [.prettyPrinted, .sortedKeys])) ?? Data()
            return [["type": "text", "text": String(data: d, encoding: .utf8) ?? "{}"]]
        }
        guard extraDefinitions.contains(where: { $0["name"] as? String == name }) else { return nil }
        if draft != nil { throw MCPToolError("\(name) isn't available while making a Magic edit.") }
        let p = model.project

        func track(_ n: String) throws -> Track {
            let u = n.uppercased().trimmingCharacters(in: .whitespaces)
            let list = u.hasPrefix("V") ? p.videoTracks : u.hasPrefix("A") ? p.audioTracks : []
            guard let i = Int(u.dropFirst()), i >= 1, i <= list.count else { throw MCPToolError("There's no \(n).") }
            return list[i - 1]
        }
        func ids(_ key: String) throws -> Set<UUID> {
            Set(try (args[key] as? [String] ?? []).map { s in
                guard let id = UUID(uuidString: s) else { throw MCPToolError("\(s) isn't an id.") }
                return id
            })
        }
        func clips(_ set: Set<UUID>) throws {
            for id in set {
                guard let c = p.clip(id) else { throw MCPToolError("No clip with id \(id.uuidString).") }
                guard !p.isLocked(c.trackID) else { throw MCPToolError("A clip is on a locked track.") }
            }
        }
        func assets() throws -> (Set<UUID>, Set<String>) {
            let a = try ids("asset_ids"), f = Set(args["folders"] as? [String] ?? [])
            for id in a where !p.assets.contains(where: { $0.id == id }) { throw MCPToolError("No library item with id \(id.uuidString).") }
            for path in f where p.folders?.contains(where: { $0.path == path }) != true && !p.assets.contains(where: { MediaFolder.contains(path, $0.path) }) {
                throw MCPToolError("No folder \(path) in the library.")
            }
            guard !a.isEmpty || !f.isEmpty else { throw MCPToolError("Give asset_ids or folders.") }
            return (a, f)
        }

        model.commitLive()
        switch name {
        case "color_match":
            let targets = try ids("clip_ids")
            guard !targets.isEmpty else { throw MCPToolError("clip_ids is needed.") }
            try clips(targets)
            let at = args["reference_time"] as? Double
            let reference: ColorMatch.Reference
            if let s = args["reference_clip_id"] as? String {
                guard let id = UUID(uuidString: s), let c = p.clip(id) else { throw MCPToolError("No clip with id \(s).") }
                guard c.kind == .video || c.kind == .image else { throw MCPToolError("\(p.name(of: c)) has no picture to match.") }
                reference = .clip(id, at: at)
            } else if let s = args["reference_asset_id"] as? String {
                guard let id = UUID(uuidString: s), p.asset(id) != nil else { throw MCPToolError("No library item with id \(s).") }
                reference = .asset(id, at: at)
            } else if let path = args["reference_path"] as? String {
                let full = (path as NSString).expandingTildeInPath
                guard FileManager.default.fileExists(atPath: full) else { throw MCPToolError("No file at \(full).") }
                reference = .file(URL(fileURLWithPath: full))
            } else {
                throw MCPToolError("Give reference_clip_id, reference_asset_id or reference_path.")
            }
            let strength = (args["strength"] as? Double ?? 1).clamped(to: 0...1)
            let done: [EditorModel.ColorMatchOutcome]
            do { done = try await model.colorMatch(Array(targets), to: reference, strength: strength, sliders: args["sliders"] as? Bool ?? false) }
            catch { throw MCPToolError(error.localizedDescription) }
            func r(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }
            return json(["matched": done.map { o -> [String: Any] in
                ["clip_id": o.clip.uuidString, "look": o.grade.look ?? "none", "exposure": r(o.grade.exposure), "contrast": r(o.grade.contrast), "saturation": r(o.grade.saturation),
                 "temperature": r(o.grade.temperature), "tint": r(o.grade.tint),
                 "shadows": [r(o.grade.shadows.x), r(o.grade.shadows.y)], "midtones": [r(o.grade.midtones.x), r(o.grade.midtones.y)],
                 "highlights": [r(o.grade.highlights.x), r(o.grade.highlights.y)],
                 "difference_before": r(o.before), "difference_after": r(o.after)]
            }])
        case "add_primitive":
            let shape = (args["shape"] as? String ?? "").lowercased()
            guard ["cube", "sphere", "cylinder", "cone", "torus", "capsule", "pyramid"].contains(shape) else { throw MCPToolError("shape is one of: cube, sphere, cylinder, cone, torus, capsule, pyramid.") }
            let hex = (args["color"] as? String ?? "CCCCCC").trimmingCharacters(in: CharacterSet(charactersIn: "#")).uppercased()
            guard hex.count == 6, hex.allSatisfy(\.isHexDigit) else { throw MCPToolError("color is a 6-digit hex like D63A2F.") }
            let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("MogaVideoEdit/Primitives", isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent("\(shape)-\(hex).moga3d")
            try JSONSerialization.data(withJSONObject: ["shape": shape, "color": hex]).write(to: file)
            let assets: [MediaAsset] = await withCheckedContinuation { cont in model.importFiles([file], offerMatch: false) { cont.resume(returning: $0) } }
            guard let asset = assets.first else { throw MCPToolError("Couldn't add the primitive to the library.") }
            draft?.addAsset(asset)
            guard args["add_to_timeline"] as? Bool ?? true else { return json(["asset_id": asset.id.uuidString]) }
            var place: [String: Any] = ["asset_id": asset.id.uuidString, "duration": args["duration"] as? Double ?? 5]
            if let v = args["start"] { place["start"] = v }
            if let v = args["track"] { place["track"] = v }
            var out = try await call("add_clip", place, model: model, client: nil, draft: draft)
            if let id = (try? JSONSerialization.jsonObject(with: Data((out.first?["text"] as? String ?? "").utf8)) as? [String: Any])?["added"] as? [[String: Any]],
               let cid = id.first?["id"] as? String {
                _ = try? await call("set_transform", ["clip_id": cid, "is_3d": true], model: model, client: nil, draft: draft)
                out = json(["asset_id": asset.id.uuidString, "clip_id": cid])
            }
            return out
        case "motion_sequence", "motion_keys", "motion_depth", "motion_anchor":
            let targets = Array(try ids("clip_ids"))
            guard !targets.isEmpty else { throw MCPToolError("clip_ids is needed.") }
            try clips(Set(targets))
            let word = args["action"] as? String ?? ""
            func fail(_ all: [String]) -> MCPToolError { MCPToolError("action is one of: \(all.joined(separator: ", ")).") }
            switch name {
            case "motion_sequence":
                guard let act = MotionTools.SequenceAction(rawValue: word) else { throw fail(MotionTools.SequenceAction.allCases.map(\.rawValue)) }
                guard targets.count > 1 else { throw MCPToolError("Give at least two clips.") }
                var ok = true
                let offset = Int((args["offset"] as? Double ?? 5).rounded()), step = Int((args["step"] as? Double ?? 1).rounded())
                var trial = p
                ok = MotionTools.sequence(targets, action: act, offsetFrames: offset, step: step, in: &trial)
                guard ok else { throw MCPToolError("Spreading them would put a clip on top of another one of its track.") }
                model.mutate({ _ = MotionTools.sequence(targets, action: act, offsetFrames: offset, step: step, in: &$0) }, action: "Sequence Layers")
                return json(["clips": model.project.clips.filter { targets.contains($0.id) }.map { ["clip_id": $0.id.uuidString, "start": ($0.start * 1000).rounded() / 1000] as [String: Any] }])
            case "motion_keys":
                guard let act = MotionTools.KeyAction(rawValue: word) else { throw fail(MotionTools.KeyAction.allCases.map(\.rawValue)) }
                var touched = 0
                model.mutate({ touched = MotionTools.keys(targets, action: act, influenceIn: args["in"] as? Double, influenceOut: args["out"] as? Double,
                                                          at: args["at"] as? Double, fps: p.fps, in: &$0) }, action: "Keyframes")
                guard touched > 0 else { throw MCPToolError("None of those clips has keyframes to change.") }
                return json(["properties_changed": touched])
            case "motion_anchor":
                guard let ax = args["x"] as? Double, let ay = args["y"] as? Double else { throw MCPToolError("x and y are needed (-1...1).") }
                for id in targets { if let c = p.clip(id), let why = MotionTools.anchorBlocker(c) { throw MCPToolError("\(p.name(of: c)) \(why).") } }
                let canvas = CGSize(width: p.width, height: p.height)
                model.mutate({ MotionTools.anchor(targets, x: ax.clamped(to: -1...1), y: ay.clamped(to: -1...1), canvas: canvas, in: &$0) }, action: "Anchor Point")
                return json(["clips": model.project.clips.filter { targets.contains($0.id) }.map { ["clip_id": $0.id.uuidString, "anchor_x": (($0.transform?.pivotX ?? 0) * 2 * 1000).rounded() / 1000, "anchor_y": (($0.transform?.pivotY ?? 0) * 2 * 1000).rounded() / 1000, "x": (($0.transform?.x ?? 0) * 1000).rounded() / 1000, "y": (($0.transform?.y ?? 0) * 1000).rounded() / 1000] as [String: Any] }])
            default:
                guard let act = MotionTools.DepthAction(rawValue: word) else { throw fail(MotionTools.DepthAction.allCases.map(\.rawValue)) }
                let step = (args["step"] as? Double ?? 200).clamped(to: -5000...5000)
                model.mutate({ MotionTools.depth(targets, action: act, step: step, in: &$0) }, action: "Depth")
                return json(["clips": model.project.clips.filter { targets.contains($0.id) }.map { ["clip_id": $0.id.uuidString, "is_3d": $0.layer3D?.is3D ?? false, "z": $0.layer3D?.posZ ?? 0] as [String: Any] }])
            }
        case "remove_track":
            let t = try track(args["track"] as? String ?? "")
            guard !t.locked else { throw MCPToolError("That track is locked.") }
            let isVideo = p.videoTracks.contains { $0.id == t.id }
            guard (isVideo ? p.videoTracks.count : p.audioTracks.count) > 1 else { throw MCPToolError("The last track of its kind can't be removed.") }
            let n = p.clips.filter { $0.trackID == t.id }.count
            model.removeTrack(t.id)
            return json(["removed_clips": n, "video_tracks": model.project.videoTracks.count, "audio_tracks": model.project.audioTracks.count])

        case "even_out_levels":
            let wanted = try ids("clip_ids")
            try clips(wanted)
            let chosen = p.clips.filter { $0.kind == .audio && (wanted.isEmpty || wanted.contains($0.id)) && !p.isLocked($0.trackID) }
            let gains = model.levelGains(of: chosen, matchOutput: args["match_output"] as? Bool ?? false)
            guard !gains.isEmpty else { throw MCPToolError("No audio with a measurable level (waveforms may still be loading).") }
            model.mutate { q in
                for i in q.clips.indices { if let g = gains[q.clips[i].id] { q.clips[i].gainDB = g } }
            }
            return json(["gain_db": Dictionary(uniqueKeysWithValues: gains.map { ($0.key.uuidString, $0.value) })])

        case "close_gaps":
            let names = args["tracks"] as? [String] ?? []
            let chosen = names.isEmpty ? (p.videoTracks + p.audioTracks).map(\.id) : try names.map { try track($0).id }
            let before = p.clips.map { "\($0.id)\($0.start)" }
            if let at = args["at"] as? Double {
                guard chosen.count == 1, let gap = p.gap(on: chosen[0], at: at) else { throw MCPToolError("Give one track with a gap at that time.") }
                model.mutate { q in _ = q.pullLeft(on: chosen[0], from: gap.end, by: gap.end - gap.start) }
            } else {
                model.closeAllGaps(on: chosen)
            }
            return json(["changed": before != model.project.clips.map { "\($0.id)\($0.start)" }, "duration": model.project.duration])

        case "ripple_trim":
            guard let side = args["side"] as? String, side == "start" || side == "end" else { throw MCPToolError("side is start or end.") }
            model.pause()
            if let t = args["time"] as? Double { model.seek(to: t) }
            let before = model.project.duration
            model.rippleTrim(head: side == "start")
            guard model.project.duration != before else { throw MCPToolError("Nothing to trim there.") }
            return json(["duration": model.project.duration, "removed_seconds": before - model.project.duration, "playhead": model.playhead])

        case "copy_properties":
            guard let from = UUID(uuidString: args["from_clip_id"] as? String ?? ""), p.clip(from) != nil else { throw MCPToolError("from_clip_id isn't a clip.") }
            let to = try ids("to_clip_ids")
            guard !to.isEmpty else { throw MCPToolError("to_clip_ids is needed.") }
            try clips(to)
            let previous = model.selection
            defer { model.selection = previous }
            let grade = args["only"] as? String == "grade"
            model.selection = grade ? [from] : p.linked([from])
            if grade {
                guard p.clip(from)?.kind == .video || p.clip(from)?.kind == .image else { throw MCPToolError("Only video and photos have a colour grade.") }
                model.copyGrade()
                model.selection = to
                model.pasteGrade()
            } else {
                model.copyProperties()
                model.selection = p.linked(to)
                model.pasteProperties()
            }
            return json(["pasted_to": to.map(\.uuidString)])

        case "remove_media":
            let (a, f) = try assets()
            let tree = MediaTree(p)
            let all = a.union(f.flatMap { tree.assets(under: $0, of: p.assets).map(\.id) })
            let used = p.clips.filter { $0.assetID.map(all.contains) == true }
            guard used.isEmpty || args["remove_clips"] as? Bool == true else {
                throw MCPToolError("\(used.count) clips use them. Pass remove_clips: true to delete those too.")
            }
            model.removeAssets(a, folders: f, ask: false)
            return json(["removed_items": all.count, "removed_clips": used.count, "items_left": model.project.assets.count])

        case "reload_media":
            let (a, f) = try assets()
            for folder in f { await model.reloadFolder(folder) }
            if !a.isEmpty { await model.reloadMedia(a) }
            return json(["reloaded": true])

        case "relink_media":
            guard let path = args["path"] as? String, FileManager.default.fileExists(atPath: path) else { throw MCPToolError("path doesn't exist.") }
            if let old = args["folder"] as? String {
                guard p.folders?.contains(where: { $0.path == old }) == true else { throw MCPToolError("No linked folder \(old).") }
                await model.relinkFolder(old, to: URL(fileURLWithPath: path).standardizedFileURL.path)
            } else {
                guard let id = UUID(uuidString: args["asset_id"] as? String ?? "") else { throw MCPToolError("Give asset_id or folder.") }
                guard await model.relink(id, to: URL(fileURLWithPath: path)) else { throw MCPToolError("That file can't stand in for this item.") }
            }
            return json(["relinked": true])

        case "export_lottie":
            let result = try LottieExporter.export(p)
            let base = ((p.exportName ?? model.title) as NSString).deletingPathExtension
            let url = URL(fileURLWithPath: args["path"] as? String
                ?? FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0].appendingPathComponent(base + ".json").path)
            guard url.pathExtension.lowercased() == "json" else { throw MCPToolError("path must end in .json.") }
            guard !FileManager.default.fileExists(atPath: url.path) else { throw MCPToolError("\(url.path) already exists.") }
            try result.json.write(to: url, options: .atomic)
            return json(["path": url.path, "layers": result.layers, "warnings": result.warnings])

        case "set_shortcut", "list_shortcuts":
            let store = ShortcutStore.shared
            if name == "set_shortcut" {
                if args["reset_all"] as? Bool == true {
                    store.resetAll()
                } else {
                    guard let a = ShortcutAction(rawValue: args["action"] as? String ?? "") else { throw MCPToolError("action is an id from list_shortcuts.") }
                    if args["reset"] as? Bool == true {
                        store.reset(a)
                    } else if args["clear"] as? Bool == true {
                        store.clear(a)
                    } else {
                        guard let key = args["key"] as? String, !key.isEmpty else { throw MCPToolError("Give key, reset or clear.") }
                        let named = ["space", "delete", "forwardDelete", "left", "right", "up", "down", "home", "end", "return", "tab", "pageUp", "pageDown"]
                        guard named.contains(key) || key.count == 1 else { throw MCPToolError("key is one character or: \(named.joined(separator: ", ")).") }
                        let taken = store.set(a, to: KeyCombo(named.contains(key) ? key : key.lowercased(),
                                                              command: args["command"] as? Bool ?? false, shift: args["shift"] as? Bool ?? false,
                                                              option: args["option"] as? Bool ?? false, control: args["control"] as? Bool ?? false))
                        return json(["action": a.rawValue, "shortcut": store.combos(a).map(\.display), "taken_from": taken?.rawValue ?? ""])
                    }
                    return json(["action": a.rawValue, "shortcut": store.combos(a).map(\.display)])
                }
            }
            return json(ShortcutAction.allCases.map {
                ["action": $0.rawValue, "title": $0.title, "shortcut": store.combos($0).map(\.display), "changed": store.isChanged($0)] as [String: Any]
            })

        default:
            return nil
        }
    }
}
