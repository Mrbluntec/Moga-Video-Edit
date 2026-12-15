import AppKit
import Foundation

struct MCPToolError: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

/// The tools agents get. Reading is instant; every change to the cut is played by the agent's own
/// cursor (dragging from the library, trimming edges, working the grade panel) and is one undo step.
@MainActor
enum MCPTools {
    static let instructions = """
    MogaVideoEdit is a video editor. Times are in seconds. Video tracks are V1, V2, … (V1 is the bottom; \
    higher tracks cover lower ones) and audio tracks are A1, A2, …. A video with sound is placed as a \
    linked pair: moving, trimming or deleting either moves both. Placing, moving or trimming a clip, \
    title or solid over another on the same track overwrites what's underneath, as on the timeline. Start with \
    get_project and list_media; analyze_media finds a clip's best moments or a song's beats; \
    look_at_media shows you a clip or photo, and get_frame shows you the cut; search_media finds shots by what they \
    show or what's said. After looking at a clip, save what you saw with note_media; list_media gives those notes \
    back next time, so trust a clip's notes and look again only for an exact frame. Each edit is shown to the person with your own cursor and can be undone with history. \
    auto_edit builds a whole cut on its own, and export delivers it to any format/codec (MP4, MOV, MKV, WebM, GIF, APNG, PNG/OpenEXR sequence, ProRes 4444/XQ, DNxHR, QT Animation RLE, CineForm, UtVideo, FFV1, VP9, AV1 with alpha, WAV/M4A/MP3/FLAC/FCPXML). Names have to be exact: list_effects (58 GPU FX with params), list_shapes, list_text_presets, list_particles, list_transitions, list_stylize, list_blend_modes and list_export_formats list every valid name. For After Effects-style 3D, use add_camera_layer, add_light_layer, add_null_3d, set_camera, set_light, set_parent and set_transform (is_3d, pos_z, rot_x/y, extrusion_depth, material options). Use set_keyframes to animate ANY property on any clip, align_clips / distribute_clips for layout, and get_ui / set_ui for panels, workspace presets, safe margins, 3D viewport views and Pen Tool; plus project tools (new_project, open_project, save_project_as, package_project, list_projects, close_project, clear_recents), settings (get_settings, set_settings) and Magic (magic).
    """

    static func failure(_ message: String) -> [String: Any] {
        ["content": [["type": "text", "text": message]], "isError": true]
    }

    // MARK: Definitions

    private static func tool(_ name: String, _ title: String, _ description: String, _ props: [String: Any] = [:],
                             required: [String] = [], readOnly: Bool = false) -> [String: Any] {
        [
            "name": name,
            "title": title,
            "description": description,
            "inputSchema": ["type": "object", "properties": props, "required": required] as [String: Any],
            "annotations": ["readOnlyHint": readOnly, "destructiveHint": false, "openWorldHint": false],
        ]
    }
    /// What an export with a loudness target came out at, measured from the file.
    static func loudnessJSON(_ r: LoudnessMeter.Result, target: Double?) -> [String: Any] {
        var d: [String: Any] = ["loudness_lufs": NSDecimalNumber(string: String(format: "%.1f", r.lufs)),
                                "true_peak_dbtp": NSDecimalNumber(string: String(format: "%.1f", r.truePeakDB))]
        if let target, abs(r.lufs - target) > 1 {
            d["note"] = String(format: "The target was %.0f LUFS; the sound is too quiet or too short to reach it.", target)
        }
        return d
    }

    private static func num(_ d: String) -> [String: Any] { ["type": "number", "description": d] }
    private static func str(_ d: String) -> [String: Any] { ["type": "string", "description": d] }

    /// Tools that delete or overwrite.
    private static let destructive: Set<String> = [
        "delete_clips", "delete_markers", "auto_edit", "save_project", "save_project_as", "package_project",
        "close_project", "close_tab", "clear_recents", "remove_track", "remove_media", "remove_camera_track",
        "ripple_trim", "set_captions", "relink_media", "set_shortcut", "copy_properties", "delete_composition",
    ]

    /// Tools that act on the app, the real project, settings or disk, not on a Magic draft.
    private static let notForDrafts: Set<String> = [
        "add_camera_layer", "add_light_layer", "add_null_3d", "align_clips", "distribute_clips",
        "set_track_target", "track_point", "make_proxies", "set_ui", "new_project", "open_project",
        "save_project_as", "package_project", "close_project", "close_tab", "clear_recents", "set_settings",
        "rename_composition", "delete_composition", "reveal_properties",
    ]

    static var definitions: [[String: Any]] {
        let all: [[String: Any]] = [
            tool("get_project", "Get project", "The sequence (size, frame rate, length), tracks, and every clip with its id, track, times, source, grade, sound and transition.", readOnly: true),
            tool("list_media", "List media", "Everything in the library: id, name, kind (video, audio, image), the folder it's in, length, size, frame rate, what it shows, whether people talk in it, and notes saved from looking at it before.", readOnly: true),
            tool("import_media", "Import media", "Adds files to the library. A folder brings in everything in it (and in folders inside it) and stays linked: files added to it later come in too, and list_media gives each item's folder.", ["paths": ["type": "array", "items": ["type": "string"], "description": "Absolute paths of files or folders."]], required: ["paths"]),
            tool("download_media", "Download media", "Downloads one music or sound file you found online and adds it to the library, ready for add_clip. Give the direct link to the audio file (an .mp3, .m4a or .wav), not a web page. Only for music that's free to use; say where you found it and what its licence allows, which is noted beside the file.",
                 ["url": str("https link to the audio file itself."), "name": str("What to call it, like the track and artist."),
                  "source_page": str("The page you found it on."), "licence": str("What the licence says, for example \"Pixabay Content License: free to use, no attribution required\".")],
                 required: ["url", "source_page", "licence"]),
            tool("analyze_media", "Analyze media", "For a video or photo: its best moments, scored for focus, exposure, color, faces and steadiness. For music: tempo, beats and where bars start. Done on this Mac; cached.",
                 ["asset_id": str("A library item's id."), "moment_length": num("Length of moments to look for, in seconds (default 2).")], required: ["asset_id"], readOnly: true),
            tool("get_transcript", "Get transcript", "What's said in a video or sound file, heard on this Mac: its sentences and pauses with their times in the file (and each word's time if you ask). Use it for anything with people talking: to cut pauses, retakes and filler, keep sentences whole, find a moment by what's said, or put pictures over the talking. Made in the background after import; cached.",
                 ["asset_id": str("A library item's id."), "words": ["type": "boolean", "description": "Also every word with its start and end (default false)."]], required: ["asset_id"], readOnly: true),
            tool("look_at_media", "Look at media", "Shows you a library item: a photo, or frames from across a video in a grid, each marked with its time in the file. Use it to see what's in each shot before choosing.",
                 ["asset_id": str("A library item's id."), "frames": ["type": "integer", "description": "How many frames from across a video (default 6, at most 12)."],
                  "times": ["type": "array", "items": ["type": "number"], "description": "Or exactly which times in the file to show, in seconds (at most 12)."]],
                 required: ["asset_id"], readOnly: true),
            tool("note_media", "Note what's in media", "Saves what you saw in a library item after looking at it, for later edits: what happens and where (times in the file), the people, the place, the light, how steady, and its best and weakest moments. Two or three short lines. list_media hands it back as \"notes\", so it needn't be looked at again. Replaces any note it had; kept on this Mac, never in the project.",
                 ["asset_id": str("A library item's id."), "notes": str("What's in it, with times, like \"0-3s girl in a high chair eating noodles; 3-8s close-up, laughing at the camera, best moment 5s; bright kitchen, handheld but steady.\"")],
                 required: ["asset_id", "notes"]),
            tool("get_frame", "Get frame", "A picture of the cut at a time (default: the playhead), 640 pixels on its longer side.", ["time": num("Seconds.")], readOnly: true),
            tool("add_clip", "Add clip", "Drags a library item onto the timeline. A video with sound brings its audio, linked.",
                 ["asset_id": str("A library item's id."), "start": num("Where on the timeline (default: the end of the track)."),
                  "track": str("V1, V2… for video and photos; A1, A2… for audio (default V1 or A1)."),
                  "source_start": num("Where in the file to start (default 0)."), "duration": num("How long (default: the rest of the file; 5 for a photo).")],
                 required: ["asset_id"]),
            tool("add_title", "Add title", "Adds a text title, typed in.", ["text": str("The words."), "start": num("Default 0."), "duration": num("Default 3."), "track": str("A video track (default: one that's free there, above V1).")], required: ["text"]),
            tool("move_clip", "Move clip", "Moves a clip (and anything linked to it) in time, and optionally to another track of the same kind.", ["clip_id": str("A clip's id."), "start": num("New start."), "track": str("Optional new track.")], required: ["clip_id", "start"]),
            tool("trim_clip", "Trim clip", "Moves a clip's start and/or end edge on the timeline (and its linked clip's). The source moves with the start edge.", ["clip_id": str("A clip's id."), "start": num("New start edge."), "end": num("New end edge.")], required: ["clip_id"]),
            tool("set_speed", "Set speed", "Speeds a clip (and its linked sound) up or slows it down, keeping the same part of the file: 4 plays four times as fast and a quarter as long (a timelapse), 0.5 is slow motion. Clips after it on the track move to stay butted up.",
                 ["clip_id": str("A clip's id."), "speed": num("0.05...100; 1 is normal.")], required: ["clip_id", "speed"]),
            tool("set_speed_ramp", "Set speed ramp", "A speed ramp on a clip (and its linked sound): it plays at `around` speed, eases into `speed` for the part of the file from `from` to `to`, then eases back. For a slow-motion moment (speed 0.25, around 1), fast-normal-fast B-roll (speed 1, around 4), or ramping into a cut (`to` left out, `speed` 4: it eases up toward the clip's end). Times are seconds in the file, like source_start. The clip's length changes; clips after it on the track move to stay butted up. remove: true takes a clip's ramp away.",
                 ["clip_id": str("A clip's id."), "speed": num("The speed from `from` to `to`, 0.05...100 (1 is normal)."),
                  "from": num("Seconds in the file where it reaches `speed` (default: the clip's start, so no ease in)."),
                  "to": num("Seconds in the file where it starts easing back (default: the clip's end, so no ease out)."),
                  "ease": num("Seconds of the file each ease takes (default 0.4)."),
                  "around": num("The speed before and after (default 1)."),
                  "remove": ["type": "boolean", "description": "Take the clip's ramp away (its speed stays)."]],
                 required: ["clip_id"]),
            tool("set_captions", "Set captions", "Captions from what's said: a caption track above the video shows the words of each captioned clip in short phrases, timed to the speech, and follows every trim and move of those clips. Give clip_ids to caption those clips' speech (a video's sound is its linked audio clip); with none, every clip of people talking is captioned (sound from video files and voiceover tracks, not music). Also sets the captions' style, and with edit fixes captions: a misheard word, a name spelled right, or a caption taken out. remove: true takes captions off clip_ids, or removes the caption track with none. Returns the captions.",
                 ["clip_ids": ["type": "array", "items": ["type": "string"], "description": "Clips whose speech to caption (or un-caption with remove)."],
                  "remove": ["type": "boolean", "description": "Take captions off instead."],
                  "size": num("Text size, 28...140 (default 64)."),
                  "position": num("Where they sit, 0.1 (top) to 0.95 (bottom) of the frame (default 0.78)."),
                  "highlight": ["type": "boolean", "description": "Light up each word as it's said (default true)."],
                  "hidden": ["type": "boolean", "description": "Hide or show the caption track (hidden captions aren't exported)."],
                  "edit": ["type": "array", "description": "Captions to change, each found by a timeline time inside it (as set_captions or get_project return them): the words it should say, or \"\" to take it out. The caption keeps its time.",
                           "items": ["type": "object", "properties": ["at": ["type": "number", "description": "Timeline seconds inside the caption."],
                                                                     "text": ["type": "string", "description": "What it should say."]],
                                     "required": ["at", "text"]]]]),
            tool("split_clip", "Split clip", "Cuts a clip (and its linked clip) in two with the blade. Returns the new right-hand pieces.", ["clip_id": str("A clip's id."), "at": num("Timeline time inside the clip.")], required: ["clip_id", "at"]),
            tool("delete_clips", "Delete clips", "Deletes clips and anything linked to them.", ["clip_ids": ["type": "array", "items": ["type": "string"]], "ripple": ["type": "boolean", "description": "Close the gap left behind (default false)."]], required: ["clip_ids"]),
            tool("set_grade", "Color", "The Color effect (look, exposure, contrast, saturation, temperature, wheels) for video and photo clips; titles and solids have their own color. Leave out what shouldn't change.",
                 ["clip_ids": ["type": "array", "items": ["type": "string"]], "look": str("A look from list_looks, a .cube file path, or \"none\"."),
                  "look_intensity": num("0...1."), "exposure": num("Stops, -2...2."), "contrast": num("-50...50."), "saturation": num("-100...100."),
                  "temperature": num("-50...50, negative is cooler."), "tint": num("-50...50, positive is toward magenta."),
                  "shadows_level": num("Brightness of the darks, -100...100: lift (positive) or crush them, the rest barely moves."),
                  "midtones_level": num("Brightness of the middle tones, -100...100, like gamma."),
                  "highlights_level": num("Brightness of the brights, -100...100: pull them down (negative) or push them up."),
                  "enabled": ["type": "boolean", "description": "false switches the grade off without losing it (not shown or exported); true switches it back on."]], required: ["clip_ids"]),
            tool("list_looks", "List looks", "The built-in looks for set_grade.", readOnly: true),
            tool("set_audio", "Set level and fades", "A clip's sound level, and its fades: a sound clip's fade its sound, a video, photo, title or solid's fade its picture (in from black, out to black).", ["clip_id": str("A clip's id."), "gain_db": num("Sound level in dB, -60...12."), "fade_in": num("Seconds."), "fade_out": num("Seconds."), "fade_in_curve": str("linear, easeIn, easeOut or smooth."), "fade_out_curve": str("linear, easeIn, easeOut or smooth.")], required: ["clip_id"]),
            tool("set_transition", "Set transition", "A transition into a clip from the clip that ends where it starts on the same track. The kind is any of the transitions in list_transitions (the names Deathcore uses work too: diagonal_wipe, cross_zoom, blinds_v…).", ["clip_id": str("The later clip's id."), "kind": ["type": "string", "enum": TransitionKind.allCases.map(\.rawValue) + ["none"]], "duration": num("Seconds (default 0.5).")], required: ["clip_id", "kind"]),
            tool("set_matte", "Set matte", "A clip's matte: another clip, on a track BEHIND this one, whose alpha (or luminance) decides what of this clip is seen. The matte clip is not drawn itself. Pass an empty matte_clip_id to take the matte off.",
                 ["clip_id": str("The masked clip's id."),
                  "matte_clip_id": str("The matte clip's id (empty removes it)."),
                  "mode": str("How the matte cuts: alpha (default), alphaInverted, luma or lumaInverted.")], required: ["clip_id"]),
            tool("make_proxies", "Make proxies", "Makes a small copy of the media (the proxy) to edit with: the editor reads the copy instead of the big file, which is what makes big footage workable. The original is untouched and is what gets exported. The proxy is made in the background with the hardware encoder.",
                 ["asset_ids": ["type": "array", "items": ["type": "string"], "description": "The library items' ids; empty means every video in the project."],
                  "width": num("The proxy's width in pixels (default 640).")], required: []),
            tool("add_track", "Add track", "Adds an empty track on top of the others of its kind.", ["kind": ["type": "string", "enum": ["video", "audio"]]], required: ["kind"]),
            tool("set_sequence", "Set sequence", "The frame size, frame rate and dynamic range of the cut.", ["width": ["type": "integer"], "height": ["type": "integer"], "fps": num("23.976, 24, 25, 29.97, 30, 50, 59.94, 60, 100, 119.88 or 120."),
                 "hdr": ["type": "boolean", "description": "true: HDR (HLG): HDR footage keeps its highlights in the viewer and the export (10-bit HEVC); false: SDR (Rec.709)."],
                 "motion_blur": ["type": "boolean", "description": "The composition's motion blur master switch (After Effects). Layers also need their own switch: set_transform motion_blur."],
                 "shutter_angle": num("Motion blur shutter angle in degrees, 0…720 (default 180)."),
                 "shutter_phase": num("Motion blur shutter phase in degrees, -360…360 (default -90)."),
                 "motion_blur_samples": ["type": "integer", "description": "Motion blur samples per frame, 2…64 (default 16)."]]),
            tool("playback", "Playback", "Play, pause or move the playhead.", ["action": ["type": "string", "enum": ["play", "pause", "seek"]], "time": num("For seek.")], required: ["action"]),
            tool("history", "Undo or redo", "Undoes or redoes the last change (each tool call is one change).", ["action": ["type": "string", "enum": ["undo", "redo"]]], required: ["action"]),
            tool("auto_edit", "Auto edit", "Builds a whole cut from the library on its own: best moments, cut to the beat of a song if there is one, titled. Replaces what's on the timeline (one undo brings it back)."),
            tool("save_project", "Save project", "Saves the project to its file. A project that's never been saved has to be saved by the person."),
        ] + moreDefinitions + extraDefinitions
        return all.map { def -> [String: Any] in
            guard destructive.contains(def["name"] as? String ?? ""),
                  var notes = def["annotations"] as? [String: Any] else { return def }
            notes["destructiveHint"] = true
            var marked = def
            marked["annotations"] = notes
            return marked
        }
    }

    // MARK: Calls

    /// El nombre del primer argumento, a cualquier profundidad, con un número fuera de ±1e9.
    static func hugeNumber(in value: Any, key: String = "arguments") -> String? {
        if let d = value as? [String: Any] { return d.lazy.compactMap { hugeNumber(in: $0.value, key: $0.key) }.first }
        if let a = value as? [Any] { return a.lazy.compactMap { hugeNumber(in: $0, key: key) }.first }
        if let n = value as? NSNumber, !(abs(n.doubleValue) <= 1e9) { return key }
        return nil
    }

    static func call(_ name: String, _ args: [String: Any], model: EditorModel, client: MCPServer.Client?,
                     draft: MCPDraft? = nil) async throws -> [[String: Any]] {
        // MOGA: un número descomunal (p. ej. 1e30) hace que `Int(_:)` aborte el proceso. Se
        // rechaza aquí, una vez, para todas las herramientas.
        if let key = hugeNumber(in: args) { throw MCPToolError("\(key) is out of range.") }
        let who = client?.name ?? "Agent"
        draft?.called(name)
        if draft != nil, notForDrafts.contains(name) || (name == "magic" && args["action"] as? String == "stop") {
            throw MCPToolError("\(name) isn't available while making a Magic edit.")
        }
        /// The project as it is now: the Magic draft's while there is one.
        func now() -> Project { draft?.project ?? model.project }
        func notInMagic() throws {
            if draft != nil { throw MCPToolError("\(name) isn't available while making a Magic edit.") }
        }
        func text(_ s: String) -> [[String: Any]] { [["type": "text", "text": s]] }
        func json(_ v: Any) -> [[String: Any]] {
            let d = (try? JSONSerialization.data(withJSONObject: v, options: [.prettyPrinted, .sortedKeys])) ?? Data()
            return text(String(data: d, encoding: .utf8) ?? "{}")
        }
        let p = now()

        switch name {
        case "get_project":
            return json(projectJSON(p, title: model.title, playhead: draft?.playhead ?? model.playhead, useProxies: model.media.useProxies))

        case "list_media":
            // Labels most of the library shares ("structure", "people" in a vlog) don't tell clips apart: left out.
            let tagged = p.assets.compactMap { model.media.sceneTags($0.id) }
            var counts: [String: Int] = [:]
            for t in tagged { for name in Set(t.tags.map(\.name)) { counts[name, default: 0] += 1 } }
            let common = tagged.count >= 4 ? Set(counts.filter { Double($0.value) >= Double(tagged.count) * 0.6 }.keys) : []
            let tree = MediaTree(p)
            return json(p.assets.map { a in
                var d = assetJSON(a, media: model.media, common: common)
                // The folder it's in, for media brought in as a folder ("B-roll / Drone").
                if let at = tree.folder(of: a) { d["folder"] = tree.label(at) }
                return d
            })

        case "list_looks":
            return json(BuiltInLook.all.map(\.name))

        case "import_media":
            try notInMagic()
            let paths = args["paths"] as? [String] ?? []
            let urls = paths.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
            let missing = urls.filter { !FileManager.default.fileExists(atPath: $0.path) }
            guard missing.isEmpty else { throw MCPToolError("No file at " + missing.map(\.path).joined(separator: ", ")) }
            let assets: [MediaAsset] = await withCheckedContinuation { cont in
                model.importFiles(urls, offerMatch: false) { cont.resume(returning: $0) }
            }
            return json(["imported": assets.map(assetJSON), "failed": urls.count - assets.count])

        case "download_media":
            guard let link = args["url"] as? String, let url = URL(string: link.trimmingCharacters(in: .whitespaces)) else {
                throw MCPToolError("url is needed: the https link to the audio file.")
            }
            let folder = MediaDownload.folder(for: model.fileURL)
            let file: URL
            do {
                file = try await MediaDownload.fetch(url, name: args["name"] as? String, sourcePage: args["source_page"] as? String,
                                                     licence: args["licence"] as? String, into: folder)
            } catch let e as MediaDownload.Failure {
                throw MCPToolError(e.message)
            }
            let assets: [MediaAsset] = await withCheckedContinuation { cont in
                model.importFiles([file], offerMatch: false) { cont.resume(returning: $0) }
            }
            guard let asset = assets.first else { throw MCPToolError("Downloaded it, but couldn't add it to the library.") }
            draft?.addAsset(asset)
            var out = assetJSON(asset)
            out["saved_to"] = file.path
            return json(["added": out, "note": "In the library now; add it with add_clip."])

        case "analyze_media":
            let asset = try assetArg(args, p)
            if asset.kind == .audio {
                guard let m = await MediaAnalyzer.music(asset.url) else { throw MCPToolError("Couldn't read the sound in \(asset.name).") }
                let bars = m.beats.indices.filter(m.isBarStart).map { round3(m.beats[$0]) }
                return json(["bpm": round3(m.bpm), "beat_length": round3(m.period), "beat_count": m.beats.count,
                             "first_beat": round3(m.beats.first ?? 0), "bar_starts": Array(bars.prefix(80))])
            }
            guard let a = await MediaAnalyzer.clip(asset.url, kind: asset.kind) else { throw MCPToolError("Couldn't look at \(asset.name).") }
            let length = (args["moment_length"] as? Double) ?? 2
            let score = AutoPlanner.scorer(a.samples)
            let moments = AutoPlanner.moments(a, limit: asset.duration, length: length, score: score)
            let mean = a.samples.map(\.luma).reduce(0, +) / Double(max(1, a.samples.count))
            var out: [String: Any] = [
                "duration": round3(min(a.duration, asset.duration)),
                "best_moments": moments.map { ["start": round3($0.start), "end": round3($0.end), "score": round3($0.score), "faces": $0.faces] },
                "average_brightness": round3(mean),
                "has_faces": a.samples.contains { $0.faces > 0 },
            ]
            if let created = a.created { out["filmed"] = ISO8601DateFormatter().string(from: created) }
            if a.samples.contains(where: { $0.utility == true }) { out["looks_like_a_screenshot_or_document"] = true }
            return json(out)

        case "get_transcript":
            let asset = try assetArg(args, p)
            guard asset.kind != .image, let url = model.media.soundURL(asset.id) else {
                return json(["asset_id": asset.id.uuidString, "status": "no_sound", "note": "\(asset.name) has no sound."])
            }
            guard Transcripts.available else {
                return json(["asset_id": asset.id.uuidString, "status": "unavailable", "note": "Hearing speech needs macOS 26 on this Mac."])
            }
            guard let t = await Transcripts.shared.ready(url) else {
                if Transcripts.shared.state(for: url) == .unsupported, let language = Transcripts.shared.unsupportedLanguage {
                    return json(["asset_id": asset.id.uuidString, "status": "unsupported_language",
                                 "note": "\(language) speech can't be transcribed on this Mac (Apple's on-device speech recognition doesn't have it). The person can choose the speech language in MogaVideoEdit's Settings › General."])
                }
                return json(["asset_id": asset.id.uuidString, "status": "failed", "note": "Couldn't hear what's said in \(asset.name)."])
            }
            return json(transcriptJSON(t, asset: asset, words: args["words"] as? Bool ?? false))

        case "look_at_media":
            let asset = try assetArg(args, p)
            guard asset.kind != .audio else { throw MCPToolError("\(asset.name) is sound only; analyze_media finds its beats.") }
            let frames = (args["frames"] as? Int) ?? 6
            let times = (args["times"] as? [Any])?.compactMap { ($0 as? Double) ?? ($0 as? Int).map(Double.init) }
            guard let sheet = await ContactSheet.make(asset, frames: frames, around: times) else { throw MCPToolError("Couldn't look at \(asset.name).") }
            let note = asset.kind == .image ? "\(asset.name), a photo." :
                "\(asset.name), \(round3(asset.duration))s long. Frames at " + sheet.times.map { String(format: "%.1fs", $0) }.joined(separator: ", ") + ", left to right, top to bottom."
            let saved = MediaNotes.note(for: asset.path).map { " Its saved notes: \($0.text) Update them with note_media if you see more." }
                ?? " Save what you see with note_media."
            return [["type": "image", "data": sheet.jpeg.base64EncodedString(), "mimeType": "image/jpeg"], ["type": "text", "text": note + saved]]

        case "note_media":
            let asset = try assetArg(args, p)
            guard let text = (args["notes"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
                throw MCPToolError("Give notes: what's in it, with times.")
            }
            MediaNotes.save(text, for: asset.path, by: client?.name)
            return [["type": "text", "text": "Saved. list_media will show it with \(asset.name)."]]

        case "get_frame":
            guard !p.clips.isEmpty else { throw MCPToolError("The timeline is empty.") }
            let t = (args["time"] as? Double) ?? draft?.playhead ?? model.playhead
            guard let img = await model.snapshot(of: p, at: t), let tiff = img.tiffRepresentation,
                  let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
                throw MCPToolError("Couldn't render a frame at \(t)s.")
            }
            return [["type": "image", "data": png.base64EncodedString(), "mimeType": "image/png"],
                    ["type": "text", "text": "Frame at \(round3(t))s."]]

        case "add_clip":
            let asset = try assetArg(args, p)
            let audioOnly = asset.kind == .audio
            let track = try trackArg(args["track"] as? String ?? (audioOnly ? "A1" : "V1"), p, kind: audioOnly ? .audio : .video)
            let start = max(0, (args["start"] as? Double) ?? (p.clips.filter { $0.trackID == track }.map(\.end).max() ?? 0))
            let source = max(0, (args["source_start"] as? Double) ?? 0)
            let untimed = asset.kind == .image || asset.kind == .model3D
            guard untimed || source < asset.duration - 0.05 else { throw MCPToolError("source_start is past the end of \(asset.name) (\(round3(asset.duration))s).") }
            let rest = untimed ? 5 : asset.duration - source
            let length = max(1 / p.fps, min((args["duration"] as? Double) ?? rest, untimed ? 3600 : rest))
            let audioTrack = audioOnly ? track : (p.freeTrack(.audio, start: start, duration: length) ?? p.audioTracks.first?.id ?? TrackToken.newAudio)
            var clips = model.makeClips(.asset(asset.id), at: p.snapFrame(start), videoTrack: audioOnly ? (p.videoTracks.first?.id ?? track) : track,
                                        audioTrack: audioTrack)
            for i in clips.indices {
                clips[i].sourceStart = asset.kind == .image ? 0 : source
                clips[i].duration = p.snapFrame(length)
            }
            guard !clips.isEmpty else { throw MCPToolError("Couldn't make a clip from \(asset.name).") }
            try await perform([.place(clips, asset: asset.id)], model, who, draft)
            return json(["added": clips.map { ["id": $0.id.uuidString, "track": trackName($0.trackID, now()), "start": round3($0.start), "end": round3($0.end)] }])

        case "add_title":
            let words = (args["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !words.isEmpty else { throw MCPToolError("The title needs some text.") }
            let start = max(0, (args["start"] as? Double) ?? 0)
            let length = max(0.2, (args["duration"] as? Double) ?? 3)
            let track: UUID
            var edits: [MagicEdit] = []
            if let name = args["track"] as? String {
                track = try trackArg(name, p, kind: .video)
            } else {
                // Above the picture: the first video track (not V1) that's free there.
                let free = p.videoTracks.dropFirst().first { t in !p.clips.contains { $0.trackID == t.id && $0.start < start + length && $0.end > start } }
                if let t = free?.id {
                    track = t
                } else if draft != nil {
                    // None free: a new one on top, in the same step as the title.
                    track = UUID()
                    edits.append(addTrackEdit(.video, id: track))
                } else {
                    model.addTrack(.video)
                    track = model.project.videoTracks.last!.id
                }
            }
            var clip = Clip(trackID: track, kind: .text, start: p.snapFrame(start), duration: p.snapFrame(length))
            clip.text.string = ""
            edits += [.place([clip], asset: nil), .type(clip.id, words)]
            try await perform(edits, model, who, draft)
            return json(["added": ["id": clip.id.uuidString, "track": trackName(track, now()), "start": round3(clip.start), "end": round3(clip.end)]])

        case "move_clip":
            let c = try clipArg(args, p)
            let start = max(0, try numArg(args, "start"))
            var tracks: [UUID: UUID] = [:]
            if let name = args["track"] as? String {
                tracks[c.id] = try trackArg(name, p, kind: c.kind.trackKind)
            }
            let ids = Array(p.unlocked(p.linked([c.id])))
            try await perform([.move(ids, from: c.start, to: p.snapFrame(start), tracks: tracks)], model, who, draft)
            return json(clipsJSON(ids, now()))

        case "trim_clip":
            let c = try clipArg(args, p)
            let ids = Array(p.unlocked(p.linked([c.id])))
            var edits: [MagicEdit] = []
            var newStart = c.start, newEnd = c.end
            if let s = args["start"] as? Double {
                // Not before the start of the file.
                let earliest = c.playsSource ? c.start - c.timelineSpan(from: 0, to: c.sourceStart) : 0
                newStart = p.snapFrame(max(max(0, earliest), s))
            }
            if let e = args["end"] as? Double {
                var latest = Double.infinity
                if c.playsSource, let limit = p.sourceLimit(c) { latest = c.start + c.timelineSpan(from: c.sourceStart, to: limit) }
                newEnd = p.snapFrame(min(latest, e))
            }
            guard newEnd - newStart >= 1 / p.fps else { throw MCPToolError("That would leave the clip with no length.") }
            if newStart != c.start { edits.append(.trimHead(ids, from: c.start, to: newStart)) }
            if newEnd != c.end { edits.append(.trimTail(ids, from: c.end, to: newEnd)) }
            guard !edits.isEmpty else { return json(clipsJSON(ids, p)) }
            try await perform(edits, model, who, draft)
            return json(clipsJSON(ids, now()))

        case "set_speed":
            let c = try clipArg(args, p)
            guard c.playsSource else { throw MCPToolError("Only video and sound clips have a speed.") }
            let speed = try numArg(args, "speed").clamped(to: 0.05...100)
            let ids = p.unlocked(p.linked([c.id]))
            let label = speed >= 1 ? String(format: "Speed ×%g", speed) : String(format: "Slow ×%g", speed)
            try await perform([.change(c.id, label) { proj in proj.setSpeed(ids: ids, speed: speed) }], model, who, draft)
            return json(clipsJSON(Array(ids), now()))

        case "set_captions":
            func number(_ k: String) -> Double? { (args[k] as? Double) ?? (args[k] as? Int).map(Double.init) }
            let given = Set((args["clip_ids"] as? [String] ?? []).compactMap(UUID.init(uuidString:)))
            if !(args["clip_ids"] as? [String] ?? []).isEmpty, given.isEmpty { throw MCPToolError("clip_ids aren't clip ids from get_project.") }
            if args["remove"] as? Bool == true {
                let targets = p.captionTargets(given)
                try await perform([.change(targets.first, given.isEmpty ? "No captions" : "Remove captions") { proj in
                    if given.isEmpty { proj.removeCaptionTrack() } else { proj.removeCaptions(targets) }
                }], model, who, draft)
                return json(["captions": captionsJSON(draft?.project ?? model.project, model)])
            }
            guard Transcripts.available else { throw MCPToolError("Captions need speech recognition, which needs macOS 26 on this Mac.") }
            let targets = p.unlocked(given.isEmpty ? (p.captions == nil ? p.defaultCaptionTargets : []) : p.captionTargets(given))
            if !given.isEmpty, targets.isEmpty { throw MCPToolError("Those clips have no sound to caption.") }
            if p.captions == nil, targets.isEmpty { throw MCPToolError("There's no one talking to caption: give clip_ids of clips with speech.") }
            if args["edit"] != nil, p.captions == nil, targets.isEmpty { throw MCPToolError("There are no captions to edit.") }
            // What's said in them, heard first, so the captions are there when this returns.
            for c in p.clips where targets.contains(c.id) {
                if let id = c.assetID, let url = model.media.soundURL(id) { _ = await Transcripts.shared.ready(url) }
            }
            // Captions to fix, found on the captions as they'll be once these clips are captioned.
            var after = p
            after.addCaptions(targets)
            let shown = CaptionLayout.blocks(after) { model.media.transcript($0.id) }
            var fixes: [(CaptionBlock, String)] = []
            for e in args["edit"] as? [[String: Any]] ?? [] {
                guard let at = (e["at"] as? Double) ?? (e["at"] as? Int).map(Double.init), let text = e["text"] as? String else {
                    throw MCPToolError("Each edit needs at (timeline seconds) and text.")
                }
                let near = shown.first { at >= $0.start && at < $0.end }
                    ?? shown.min { abs(($0.start + $0.end) / 2 - at) < abs(($1.start + $1.end) / 2 - at) }.flatMap { b in
                        at >= b.start - 0.5 && at < b.end + 0.5 ? b : nil
                    }
                guard let b = near else { throw MCPToolError("No caption at \(String(format: "%.2f", at))s.") }
                fixes.append((b, text))
            }
            let size = number("size").map { $0.clamped(to: CaptionStyle.sizeRange) }
            let position = number("position").map { $0.clamped(to: 0.1...0.95) }
            let highlight = args["highlight"] as? Bool, hidden = args["hidden"] as? Bool
            try await perform([.change(targets.first, "Captions") { proj in
                proj.addCaptions(targets)
                if let size { proj.captions?.style.size = size }
                if let position { proj.captions?.style.y = position }
                if let highlight { proj.captions?.style.highlight = highlight }
                if let hidden { proj.captions?.hidden = hidden }
                for (b, text) in fixes { proj.setCaptionText(b, to: text) }
            }], model, who, draft)
            return json(["captions": captionsJSON(draft?.project ?? model.project, model)])

        case "set_speed_ramp":
            let c = try clipArg(args, p)
            guard c.playsSource else { throw MCPToolError("Only video and sound clips have a speed.") }
            let ids = p.unlocked(p.linked([c.id]))
            func number(_ k: String) -> Double? { (args[k] as? Double) ?? (args[k] as? Int).map(Double.init) }
            if args["remove"] as? Bool == true {
                try await perform([.change(c.id, "No ramp") { proj in proj.retime(ids: ids) { $0.ramp = nil } }], model, who, draft)
                return json(clipsJSON(Array(ids), now()))
            }
            guard let speed = number("speed")?.clamped(to: 0.05...100) else { throw MCPToolError("speed is needed (or remove: true).") }
            let s0 = c.sourceStart, L = max(1e-6, c.sourceLength), s1 = s0 + L
            let ease = max(0.04, number("ease") ?? 0.4)
            let around = (number("around") ?? 1).clamped(to: 0.05...100)
            let from = number("from").map { min(max($0, s0), s1) }
            let to = number("to").map { min(max($0, from ?? s0), s1) }
            guard from != nil || to != nil else { throw MCPToolError("Give from and/or to (seconds in the file); for one speed throughout, use set_speed.") }
            let f = { (s: Double) in min(1, max(0, (s - s0) / L)) }
            var points = (0.0, 0.0, 1.0, 1.0)
            if let from, from > s0 + 1e-3 { points.0 = f(from - ease); points.1 = f(from) }
            if let to, to < s1 - 1e-3 { points.2 = f(to); points.3 = f(to + ease) }
            if points.1 - points.0 < 0.001, points.3 - points.2 < 0.001 { throw MCPToolError("That ramp would sit outside the clip: from and to should be inside its part of the file (\(String(format: "%.2f", s0))–\(String(format: "%.2f", s1))s).") }
            let label = speed < around ? "Slow-mo ramp" : "Speed ramp"
            try await perform([.change(c.id, label) { proj in
                proj.setRamp(ids: ids, speed: speed, points: points, start: around, end: around)
            }], model, who, draft)
            return json(clipsJSON(Array(ids), now()))

        case "split_clip":
            let c = try clipArg(args, p)
            let at = p.snapFrame(try numArg(args, "at"))
            guard at > c.start + 0.5 / p.fps, at < c.end - 0.5 / p.fps else { throw MCPToolError("\(round3(at))s isn't inside the clip (\(round3(c.start))–\(round3(c.end))).") }
            let ids = Array(p.unlocked(p.linked([c.id])))
            var pieces: [UUID: UUID] = [:]
            for id in ids { pieces[id] = UUID() }
            try await perform([.blade(ids, at: at, pieces: pieces, link: UUID())], model, who, draft)
            return json(["left": clipsJSON(ids, now()), "right": clipsJSON(ids.compactMap { pieces[$0] }, now())])

        case "delete_clips":
            let raw = args["clip_ids"] as? [String] ?? []
            let ids = try raw.map { s -> UUID in
                guard let id = UUID(uuidString: s), p.clip(id) != nil else { throw MCPToolError("No clip with id \(s).") }
                return id
            }
            let all = Array(p.unlocked(p.linked(Set(ids))))
            guard !all.isEmpty else { throw MCPToolError("Nothing to delete (locked tracks?).") }
            try await perform([.remove(all, ripple: args["ripple"] as? Bool ?? false)], model, who, draft)
            return text("Deleted \(all.count) clip\(all.count == 1 ? "" : "s").")

        case "set_grade":
            let raw = args["clip_ids"] as? [String] ?? (args["clip_id"] as? String).map { [$0] } ?? []
            var edits: [MagicEdit] = []
            for s in raw {
                guard let id = UUID(uuidString: s), let c = p.clip(id) else { throw MCPToolError("No clip with id \(s).") }
                guard c.kind != .audio else { throw MCPToolError("\(p.name(of: c)) is sound; it has no color.") }
                guard c.kind == .video || c.kind == .image else {
                    throw MCPToolError("\(p.name(of: c)) is a \(c.kind == .text ? "title: its color, outline and shadow are set with set_title_style" : "solid: its color is set with set_solid_color"), not graded.")
                }
                if let look = args["look"] as? String {
                    if look.lowercased() == "none" {
                        edits.append(.change(id, "No look") { proj in
                            if let i = proj.index(of: id) { var g = proj.clips[i].grade ?? ColorGrade(); g.look = nil; proj.clips[i].grade = g.isNeutral ? nil : g }
                        })
                    } else {
                        let path = (look as NSString).expandingTildeInPath
                        if BuiltInLook.named(look) == nil, path.lowercased().hasSuffix(".cube") {
                            guard FileManager.default.fileExists(atPath: path) else { throw MCPToolError("No file at \(path).") }
                            guard GradeBaker.cubeFile(path) != nil else {
                                throw MCPToolError("\((path as NSString).lastPathComponent) isn't a 3D .cube LUT MogaVideoEdit can read (it needs a LUT_3D_SIZE line and that many³ rows of three numbers).")
                            }
                        }
                        guard BuiltInLook.named(look) != nil || (path.lowercased().hasSuffix(".cube") && GradeBaker.cubeFile(path) != nil) else {
                            throw MCPToolError("No look called \(look). list_looks has the built-in ones.")
                        }
                        edits.append(.look(id, name: BuiltInLook.named(look) != nil ? look : path))
                    }
                }
                for key in MagicGradeKey.allCases {
                    let field = key == .exposure ? "exposure" : key == .contrast ? "contrast" : "saturation"
                    if let v = args[field] as? Double { edits.append(.grade(id, key, to: v.clamped(to: key.range))) }
                }
                let intensity = args["look_intensity"] as? Double, temp = args["temperature"] as? Double, tint = args["tint"] as? Double
                let lows = args["shadows_level"] as? Double, mids = args["midtones_level"] as? Double, highs = args["highlights_level"] as? Double
                let enabled = args["enabled"] as? Bool
                if intensity != nil || temp != nil || tint != nil || lows != nil || mids != nil || highs != nil || enabled != nil {
                    edits.append(.change(id, "Color") { proj in
                        guard let i = proj.index(of: id) else { return }
                        var g = proj.clips[i].grade ?? ColorGrade()
                        if let intensity { g.lookIntensity = intensity.clamped(to: 0...1) }
                        if let temp { g.temperature = temp.clamped(to: -50...50) }
                        if let tint { g.tint = tint.clamped(to: -50...50) }
                        if let lows { g.shadowsLevel = lows.clamped(to: -100...100) }
                        if let mids { g.midtonesLevel = mids.clamped(to: -100...100) }
                        if let highs { g.highlightsLevel = highs.clamped(to: -100...100) }
                        if let enabled { g.off = !enabled }
                        proj.clips[i].grade = g.isNeutral ? nil : g
                    })
                }
            }
            guard !edits.isEmpty else { throw MCPToolError("Nothing to change: give clip_ids and at least one setting.") }
            try await perform(edits, model, who, draft)
            return json(clipsJSON(raw.compactMap(UUID.init(uuidString:)), now()))

        case "set_audio":
            let c = try clipArg(args, p)
            var edits: [MagicEdit] = []
            if let g = args["gain_db"] as? Double { edits.append(.gain(c.id, from: c.gainDB, to: g.clamped(to: -60...12))) }
            if let f = args["fade_in"] as? Double { edits.append(.fadeIn(c.id, to: max(0, min(f, c.duration)))) }
            if let f = args["fade_out"] as? Double { edits.append(.fadeOut(c.id, to: max(0, min(f, c.duration)))) }
            func curve(_ key: String) throws -> FadeCurve? {
                guard let s = args[key] as? String else { return nil }
                guard let v = FadeCurve(rawValue: s) else { throw MCPToolError("\(key) is linear, easeIn, easeOut or smooth.") }
                return v
            }
            let inCurve = try curve("fade_in_curve"), outCurve = try curve("fade_out_curve")
            if inCurve != nil || outCurve != nil {
                edits.append(.change(c.id, "Fade curve") { q in
                    guard let i = q.clips.firstIndex(where: { $0.id == c.id }) else { return }
                    if let inCurve { q.clips[i].fadeInCurve = inCurve }
                    if let outCurve { q.clips[i].fadeOutCurve = outCurve }
                })
            }
            guard !edits.isEmpty else { throw MCPToolError("Give gain_db, fade_in, fade_out or a fade curve.") }
            try await perform(edits, model, who, draft)
            return json(clipsJSON([c.id], now()))

        case "set_transition":
            let c = try clipArg(args, p)
            let kindName = args["kind"] as? String ?? "dissolve"
            if kindName == "none" {
                try await perform([.change(c.id, "No transition") { proj in if let i = proj.index(of: c.id) { proj.clips[i].transitionIn = nil } }], model, who, draft)
            } else {
                guard let kind = TransitionKind.named(kindName) else { throw MCPToolError("kind is one of the transitions in list_transitions (dissolve, dipToBlack, wipe, diagonal_wipe, blinds, flash, blur, slide, push, drop, zoom, cross_zoom, iris, clock, checker, spiral, star, heart, kaleidoscope, glitch, neon, mosaic, shatter, burn, …) or none.") }
                guard p.clips.contains(where: { $0.trackID == c.trackID && $0.id != c.id && abs($0.end - c.start) < 1e-3 }) else {
                    throw MCPToolError("Nothing ends where this clip starts on its track, so there's nothing to transition from.")
                }
                let t = Transition(kind: kind, duration: max(0.04, (args["duration"] as? Double) ?? 0.5))
                try await perform([.transition(c.id, t)], model, who, draft)
            }
            return json(clipsJSON([c.id], now()))

        case "set_matte":
            let c = try clipArg(args, p)
            var mate: UUID?
            if let s = args["matte_clip_id"] as? String, !s.trimmingCharacters(in: .whitespaces).isEmpty {
                guard let id = UUID(uuidString: s), let mc = p.clip(id) else {
                    throw MCPToolError("No clip with id \(s). get_project has them.")
                }
                guard mc.id != c.id else { throw MCPToolError("A clip cannot be its own matte.") }
                // El mate va en una pista de detrás: si fuese delante, taparía al clip enmascarado.
                let miPista = p.videoTracks.firstIndex { $0.id == c.trackID }
                let suPista = p.videoTracks.firstIndex { $0.id == mc.trackID }
                guard let mi = miPista, let su = suPista, su < mi else {
                    throw MCPToolError("\(p.name(of: mc)) is not on a track behind \(p.name(of: c)); the matte has to be drawn first.")
                }
                mate = id
            }
            let modo: MatteMode = {
                guard let s = (args["mode"] as? String)?.lowercased() else { return .alpha }
                switch s {
                case "alphainverted", "alpha_inverted": return .alphaInverted
                case "luma", "luminance": return .luma
                case "lumainverted", "luma_inverted", "luminanceinverted": return .lumaInverted
                default: return .alpha
                }
            }()
            try await perform([.change(c.id, "Matte") { q in
                if let i = q.index(of: c.id) {
                    q.clips[i].matteClipID = mate
                    q.clips[i].matteMode = mate == nil ? nil : modo
                }
            }], model, who, draft)
            return json(clipsJSON([c.id], now()))

        case "make_proxies":
            var ids: Set<UUID>?
            if let arr = args["asset_ids"] as? [String] {
                ids = Set(arr.compactMap { UUID(uuidString: $0) })
            }
            let width = Int(((args["width"] as? Double) ?? 640).clamped(to: 16...7680))
            let n = await model.makeProxies(ids: ids, width: width)
            return text("Made \(n) prox\(n == 1 ? "y" : "ies").")

        case "add_track":
            let kind: TrackKind = (args["kind"] as? String) == "audio" ? .audio : .video
            if let draft { draft.apply([addTrackEdit(kind, id: UUID())]) } else { model.addTrack(kind) }
            let tracks = now().tracks(kind)
            return text("Added \(kind == .video ? "V" : "A")\(tracks.count).")

        case "set_sequence":
            var size: (Int, Int)?
            if let w = args["width"] as? Int, let h = args["height"] as? Int {
                guard w >= 16, h >= 16, w <= 8192, h <= 8192 else { throw MCPToolError("Width and height are 16…8192.") }
                size = (w, h)
            }
            let fps = (args["fps"] as? Double).map(EditorModel.standardFPS)
            let hdr = args["hdr"] as? Bool
            let blurOn = args["motion_blur"] as? Bool
            let angle = double(args["shutter_angle"]), phase = double(args["shutter_phase"])
            let samples = double(args["motion_blur_samples"]).map { Int($0.rounded().clamped(to: 2...64)) }
            let setsBlur = blurOn != nil || angle != nil || phase != nil || samples != nil
            let blur: (inout Project) -> Void = { proj in
                guard setsBlur else { return }
                var m = proj.motionBlur ?? MotionBlur(enabled: false)
                if let blurOn { m.enabled = blurOn }
                if let angle { m.shutterAngle = angle.clamped(to: MotionBlur.angleRange) }
                if let phase { m.shutterPhase = phase.clamped(to: MotionBlur.phaseRange) }
                if let samples { m.samples = samples }
                proj.motionBlur = m
            }
            if let draft {
                draft.apply([.change(nil, "Sequence") { proj in
                    if let size { proj.width = size.0; proj.height = size.1 }
                    if let fps { proj.fps = fps }
                    if let hdr { proj.hdr = hdr ? true : nil }
                    blur(&proj)
                    if size != nil || fps != nil || hdr != nil { proj.settingsLocked = true }
                }])
            } else {
                if let size { model.setSequence(width: size.0, height: size.1) }
                if let fps { model.setFPS(fps) }
                if let hdr { model.setHDR(hdr) }
                if setsBlur { model.mutate { blur(&$0) } }
            }
            let q = now()
            var reply: [String: Any] = ["width": q.width, "height": q.height, "fps": q.fps, "hdr": q.isHDR]
            if let m = q.motionBlur { reply["motion_blur"] = motionBlurJSON(m) }
            return json(reply)

        case "playback":
            if let draft {
                // Nothing plays during a Magic edit; seeking moves get_frame's default time.
                if args["action"] as? String == "seek" { draft.playhead = max(0, try numArg(args, "time")) }
                return text("Playhead at \(String(format: "%.3f", draft.playhead))s. Playback is off while making a Magic edit; use get_frame to see the cut.")
            }
            switch args["action"] as? String {
            case "play": model.play()
            case "pause": model.pause()
            case "seek": model.seek(to: max(0, try numArg(args, "time")))
            default: throw MCPToolError("action is play, pause or seek.")
            }
            return text("Playhead at \(String(format: "%.3f", model.playhead))s, \(model.isPlaying ? "playing" : "paused").")

        case "history":
            if let draft {
                switch args["action"] as? String {
                case "undo":
                    guard draft.canUndo else { throw MCPToolError("Nothing to undo.") }
                    draft.undo()
                case "redo":
                    guard draft.canRedo else { throw MCPToolError("Nothing to redo.") }
                    draft.redo()
                default: throw MCPToolError("action is undo or redo.")
                }
                return text("Done. \(draft.project.clips.count) clips on the timeline.")
            }
            switch args["action"] as? String {
            case "undo":
                guard model.canUndo else { throw MCPToolError("Nothing to undo.") }
                model.undo()
            case "redo":
                guard model.canRedo else { throw MCPToolError("Nothing to redo.") }
                model.redo()
            default: throw MCPToolError("action is undo or redo.")
            }
            return text("Done. \(model.project.clips.count) clips on the timeline.")

        case "auto_edit":
            try notInMagic()
            while MagicShow.isRunning || MagicState.shared.busy { try? await Task.sleep(nanoseconds: 50_000_000) }
            MagicShow.start(model: model, fromMouse: false)
            try? await Task.sleep(nanoseconds: 100_000_000)
            while MagicShow.isRunning || MagicState.shared.busy { try? await Task.sleep(nanoseconds: 100_000_000) }
            return json(projectJSON(model.project, title: model.title, playhead: model.playhead, useProxies: model.media.useProxies))

        case "save_project":
            try notInMagic()
            guard model.fileURL != nil else { throw MCPToolError("This project has never been saved; ask the person to save it (File > Save).") }
            model.save()
            return text("Saved.")

        default:
            if let out = try await callExtra(name, args, model: model, draft: draft) { return out }
            if let out = try await callMore(name, args, model: model, who: who, draft: draft) { return out }
            throw MCPToolError("No tool called \(name).")
        }
    }

    // MARK: Performing

    /// Plays edits with the agent's cursor and waits until they're done; during a Magic edit, just
    /// makes them in the draft.
    private static func motionBlurJSON(_ m: MotionBlur) -> [String: Any] {
        ["enabled": m.enabled, "shutter_angle": m.shutterAngle, "shutter_phase": m.shutterPhase, "samples": m.samples]
    }

    private static func perform(_ edits: [MagicEdit], _ model: EditorModel, _ who: String, _ draft: MCPDraft?) async throws {
        if let draft { return draft.apply(edits) }
        reveal(edits, model)
        let color = Self.color(for: who)
        let start = AgentPresence.shared.take(who)
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            Task { @MainActor in
                await MagicShow.perform(model: model, edits: edits, as: MagicShow.Performer(name: who, color: color, start: start) { _ in
                    cont.resume()
                })
            }
        }
    }

    /// Scrolls the timeline so what's being edited is in view.
    private static func reveal(_ edits: [MagicEdit], _ model: EditorModel) {
        var times: [Double] = []
        for e in edits {
            switch e {
            case .place(let clips, _): times += clips.flatMap { [$0.start, $0.end] }
            case .move(_, let from, let to, _): times += [from, to]
            case .trimHead(_, let from, let to), .trimTail(_, let from, let to): times += [from, to]
            case .blade(_, let at, _, _): times.append(at)
            default: times += e.clipIDs.compactMap { model.project.clip($0) }.flatMap { [$0.start, $0.end] }
            }
        }
        guard let lo = times.min(), let hi = times.max() else { return }
        let v = model.view
        let first = Double(v.scrollX / v.pps), last = Double((v.scrollX + v.viewWidth) / v.pps)
        guard lo < first || hi > last else { return }
        if hi - lo > last - first {
            model.setView(pps: (v.viewWidth - 80) / CGFloat(max(1, hi - lo)), scrollX: CGFloat(lo) * ((v.viewWidth - 80) / CGFloat(max(1, hi - lo))) - 40)
        } else {
            model.setView(scrollX: CGFloat(lo) * v.pps - v.viewWidth * 0.2)
        }
    }

    /// Claude in its orange, OpenAI's agents in their green, anyone else in a colour of their own.
    static func color(for name: String) -> NSColor {
        switch name {
        case "Claude": return NSColor(srgbRed: 0.85, green: 0.47, blue: 0.34, alpha: 1)
        case "Codex", "ChatGPT": return NSColor(srgbRed: 0.06, green: 0.64, blue: 0.50, alpha: 1)
        case "Antigravity": return NSColor(srgbRed: 0.26, green: 0.52, blue: 0.96, alpha: 1)
        default:
            var h: UInt64 = 1469598103934665603
            for b in name.utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
            return NSColor(hue: CGFloat(h % 360) / 360, saturation: 0.65, brightness: 0.95, alpha: 1)
        }
    }

    // MARK: Arguments

    private static func numArg(_ args: [String: Any], _ key: String) throws -> Double {
        if let d = args[key] as? Double { return d }
        if let i = args[key] as? Int { return Double(i) }
        throw MCPToolError("\(key) is needed, in seconds.")
    }

    private static func assetArg(_ args: [String: Any], _ p: Project) throws -> MediaAsset {
        guard let s = args["asset_id"] as? String else { throw MCPToolError("asset_id is needed (see list_media).") }
        guard let a = p.assets.first(where: { $0.id.uuidString == s.uppercased() || $0.name == s }) else {
            throw MCPToolError("No library item with id \(s). list_media has them.")
        }
        return a
    }

    private static func clipArg(_ args: [String: Any], _ p: Project) throws -> Clip {
        guard let s = args["clip_id"] as? String else { throw MCPToolError("clip_id is needed (see get_project).") }
        guard let id = UUID(uuidString: s), let c = p.clip(id) else { throw MCPToolError("No clip with id \(s). get_project has them.") }
        guard !p.isLocked(c.trackID) else { throw MCPToolError("That clip is on a locked track.") }
        return c
    }

    private static func trackArg(_ name: String, _ p: Project, kind: TrackKind) throws -> UUID {
        let n = name.uppercased().trimmingCharacters(in: .whitespaces)
        let prefix = kind == .video ? "V" : "A"
        guard n.hasPrefix(prefix), let i = Int(n.dropFirst()), i >= 1 else {
            throw MCPToolError("\(name) isn't a \(kind == .video ? "video track (V1, V2…)" : "audio track (A1, A2…)").")
        }
        let tracks = p.tracks(kind)
        guard i <= tracks.count else { throw MCPToolError("There's no \(n); there are \(tracks.count). add_track adds one.") }
        guard !tracks[i - 1].locked else { throw MCPToolError("\(n) is locked.") }
        return tracks[i - 1].id
    }

    // MARK: JSON

    /// Three decimal places, written as such ("5.417", not "5.4169999999999998").
    private static func round3(_ v: Double) -> NSDecimalNumber { NSDecimalNumber(string: String(format: "%.3f", v)) }

    static func trackName(_ id: UUID, _ p: Project) -> String {
        if let i = p.trackIndex(id, kind: .video) { return "V\(i + 1)" }
        if let i = p.trackIndex(id, kind: .audio) { return "A\(i + 1)" }
        return "?"
    }

    /// A transcript in file seconds: sentences, the pauses between talking (and before and after it), and
    /// words if asked for.
    private static func transcriptJSON(_ t: Transcript, asset a: MediaAsset, words: Bool) -> [String: Any] {
        var d: [String: Any] = ["asset_id": a.id.uuidString, "name": a.name, "duration": round3(a.duration)]
        guard !t.isEmpty else {
            d["status"] = "no_speech"
            d["note"] = "Nobody talks in it (or only music or noise)."
            return d
        }
        d["status"] = "ready"
        d["language"] = t.language
        d["times"] = "Seconds in the file. A clip plays the file from its source_start."
        d["sentences"] = t.sentences().map { ["start": round3($0.start), "end": round3($0.end), "text": $0.text] }
        // Silence of half a second or more, which is where cuts can go (filler like "um" isn't written
        // out, so it shows as a pause).
        let talk = t.speech()
        var pauses: [[String: Any]] = []
        var at = 0.0
        for s in talk {
            if s.start - at >= 0.5 { pauses.append(["start": round3(at), "end": round3(s.start)]) }
            at = s.end
        }
        if a.duration - at >= 0.5 { pauses.append(["start": round3(at), "end": round3(a.duration)]) }
        d["pauses"] = pauses
        if words { d["words"] = t.words.map { [round3($0.start), round3($0.end), $0.text] as [Any] } }
        return d
    }

    private static func assetJSON(_ a: MediaAsset) -> [String: Any] {
        var d: [String: Any] = ["id": a.id.uuidString, "name": a.name, "kind": a.kind.rawValue, "path": a.path]
        if a.kind != .image { d["duration"] = round3(a.duration) }
        if a.kind != .audio { d["width"] = a.width; d["height"] = a.height }
        if a.kind == .video { d["fps"] = round3(a.fps); d["has_audio"] = a.hasAudio }
        return d
    }

    /// A library item with whether people talk in it (once it's been heard), for list_media.
    @MainActor private static func assetJSON(_ a: MediaAsset, media: MediaStore, common: Set<String> = []) -> [String: Any] {
        var d = assetJSON(a)
        if let s = media.sceneTags(a.id) {
            let shows = s.top(20).filter { !common.contains($0) }.prefix(8)
            if !shows.isEmpty { d["shows"] = Array(shows) }
        }
        if let n = MediaNotes.note(for: a.path) { d["notes"] = n.text }
        if let t = media.transcript(a.id) {
            d["speech"] = !t.isEmpty
            if !t.isEmpty { d["says"] = String(t.text.prefix(120)) + (t.text.count > 120 ? "…" : "") }
        }
        return d
    }

    private static func clipsJSON(_ ids: [UUID], _ p: Project) -> [[String: Any]] {
        ids.compactMap { p.clip($0) }.map { clipJSON($0, p) }
    }

    private static func clipJSON(_ c: Clip, _ p: Project) -> [String: Any] {
        var d: [String: Any] = ["id": c.id.uuidString, "name": p.name(of: c), "kind": c.kind.rawValue, "track": trackName(c.trackID, p),
                                "start": round3(c.start), "end": round3(c.end), "duration": round3(c.duration)]
        if c.kind.usesSource { d["source_start"] = round3(c.sourceStart); d["asset_id"] = c.assetID?.uuidString ?? "" }
        if c.speed != 1 { d["speed"] = c.speed }
        if c.isRamped, let r = c.ramp {
            // Speed ramp, in seconds of the file (as set_speed_ramp takes them): `speed` from `from` to `to`,
            // easing from `start_speed` before and to `end_speed` after.
            d["speed_ramp"] = ["from": r.inTo, "to": r.outFrom, "ease_in": r.inTo - r.inFrom, "ease_out": r.outTo - r.outFrom,
                               "start_speed": r.startSpeed, "end_speed": r.endSpeed]
        }
        if c.isReversed { d["reversed"] = true }
        if c.isFreeze { d["freeze_frame"] = true }
        if let link = c.linkID, let other = p.clips.first(where: { $0.linkID == link && $0.id != c.id }) { d["linked_to"] = other.id.uuidString }
        if c.kind == .audio || c.gainDB != 0 { d["gain_db"] = round3(c.gainDB) }
        if c.fadeIn > 0 { d["fade_in"] = round3(c.fadeIn) }
        if c.fadeIn > 0, let v = c.fadeInCurve { d["fade_in_curve"] = v.rawValue }
        if c.fadeOut > 0, let v = c.fadeOutCurve { d["fade_out_curve"] = v.rawValue }
        if c.fadeOut > 0 { d["fade_out"] = round3(c.fadeOut) }
        if let t = c.transitionIn { d["transition_in"] = ["kind": t.kind.rawValue, "duration": t.duration] }
        if c.kind == .text {
            d["text"] = c.text.string
            d["style"] = ["font": c.text.fontName.isEmpty ? "System" : c.text.fontName, "size": round3(c.text.size), "bold": c.text.bold,
                          "color": hex(c.text.color), "x": round3(c.text.x), "y": round3(c.text.y)]
        }
        if c.kind == .solid { d["color"] = hex(c.color) }
        if let tf = c.transform, !tf.isIdentity {
            var t: [String: Any] = ["scale": round3(tf.scale), "x": round3(tf.x), "y": round3(tf.y)]
            if tf.anchorX != nil || tf.anchorY != nil { t["anchor_x"] = round3(tf.pivotX); t["anchor_y"] = round3(tf.pivotY) }
            // An animated zoom: seconds into the clip that it moves in and out.
            if let z = tf.zoom {
                var zd: [String: Any] = ["mode": z.mode == .zoomIn ? "in" : z.mode == .zoomOut ? "out" : "in_out", "smooth": z.smooth]
                if let from = z.from { zd["from"] = round3(from) }
                if z.mode != .zoomOut { zd["in"] = [round3(z.p1), round3(z.p2)] }
                if z.mode != .zoomIn { zd["out"] = [round3(z.p3), round3(z.p4)] }
                t["zoom"] = zd
            }
            if let xm = tf.xMove {
                var xd: [String: Any] = ["mode": xm.mode == .zoomIn ? "in" : xm.mode == .zoomOut ? "out" : "in_out", "from": round3(xm.from), "smooth": xm.smooth]
                if xm.mode != .zoomOut { xd["in"] = [round3(xm.p1), round3(xm.p2)] }
                if xm.mode != .zoomIn { xd["out"] = [round3(xm.p3), round3(xm.p4)] }
                t["x_move"] = xd
            }
            if let ym = tf.yMove {
                var yd: [String: Any] = ["mode": ym.mode == .zoomIn ? "in" : ym.mode == .zoomOut ? "out" : "in_out", "from": round3(ym.from), "smooth": ym.smooth]
                if ym.mode != .zoomOut { yd["in"] = [round3(ym.p1), round3(ym.p2)] }
                if ym.mode != .zoomIn { yd["out"] = [round3(ym.p3), round3(ym.p4)] }
                t["y_move"] = yd
            }
            d["transform"] = t
        }
        // An analysed camera: what was measured and how far it moved.
        if let tr = c.track {
            var t: [String: Any] = ["mode": tr.planar ? "camera" : "point", "samples": tr.samples.count,
                                    "anchor": round3(tr.anchor)]
            if tr.planar, !tr.samples.isEmpty {
                let rots = tr.samples.map(\.rot), scls = tr.samples.map(\.scl)
                let dxs = tr.samples.map(\.dx), dys = tr.samples.map(\.dy)
                t["rotation"] = [round3(rots.min() ?? 0), round3(rots.max() ?? 0)]
                t["scale"] = [round3(scls.min() ?? 1), round3(scls.max() ?? 1)]
                t["x"] = [round3(dxs.min() ?? 0), round3(dxs.max() ?? 0)]
                t["y"] = [round3(dys.min() ?? 0), round3(dys.max() ?? 0)]
            }
            if let lost = tr.lostAt { t["lost_at"] = round3(lost) }
            if !tr.cuts.isEmpty { t["cuts"] = tr.cuts.map { round3($0) } }
            d["tracking"] = t
        }
        if c.motionBlur == true { d["motion_blur"] = true }
        // MOGA: el 3D de la capa (su profundidad y sus giros).
        if let l3 = c.layer3D, l3.is3D {
            d["3d"] = ["depth": round3(l3.posZ), "rotation_x": round3(l3.rotX), "rotation_y": round3(l3.rotY),
                       "anchor_z": round3(l3.anchorZ)]
            // MOGA: el padre del que hereda la transformación.
            if let padre = l3.parentID, let pc = p.clip(padre) {
                d["parent"] = ["clip_id": pc.id.uuidString, "name": p.name(of: pc)]
            }
        }
        // Added effects (an "on": false one is kept but not drawn).
        if let m = c.mask {
            d["mask"] = ["on": m.on, "x": round3(m.x), "y": round3(m.y), "width": round3(m.width), "height": round3(m.height),
                         "feather": round3(m.feather), "corners": round3(m.corners),
                         "shadow": round3(m.shadow ?? 0)] as [String: Any]
        }
        if let pid = c.precompID { d["precomp_id"] = pid.uuidString }
        // MOGA: máscaras vectoriales.
        if let vm = c.vectorMasks, !vm.isEmpty {
            d["vector_masks"] = vm.map { m -> [String: Any] in
                ["shape": m.shape.rawValue, "mode": m.mode.rawValue,
                 "x": round3(m.x), "y": round3(m.y), "width": round3(m.width), "height": round3(m.height),
                 "corner": round3(m.corner * 100), "points": m.points, "inner": round3(m.inner * 100),
                 "feather": round3(m.feather), "expansion": round3(m.expansion), "opacity": round3(m.opacity * 100),
                 "inverted": m.inverted, "offset_x": round3(m.offsetX), "offset_y": round3(m.offsetY),
                 "follows_track": m.followsTrack,
                 "closed": m.path.closed,
                 "stroke_width": round3(m.strokeWidth),
                 "stroke_color": m.strokeColor.map(hex) ?? NSNull(),
                 "stroke_opacity": round3(m.strokeOpacity * 100),
                 "fill_enabled": m.fillEnabled,
                 "stroke_cap": m.strokeCap,
                 "stroke_join": m.strokeJoin,
                 "miter_limit": round3(m.miterLimit),
                 "dash_length": round3(m.dashLength),
                 "dash_gap": round3(m.dashGap),
                 "dash_offset": round3(m.dashOffset),
                 "trim_start": round3(m.trimStart),
                 "trim_end": round3(m.trimEnd),
                 "trim_offset": round3(m.trimOffset),
                 "taper_start_length": round3(m.taperStartLength),
                 "taper_end_length": round3(m.taperEndLength),
                 "taper_start_width": round3(m.taperStartWidth),
                 "taper_end_width": round3(m.taperEndWidth),
                 "wave_amount": round3(m.waveAmount),
                 "wave_length": round3(m.waveLength),
                 "wave_phase": round3(m.wavePhase),
                 "brush_hardness": round3(m.brushHardness),
                 "paint_style": m.paintStyle,
                 "nodes": m.path.vertices.count] as [String: Any]
            }
        }
        if let hs = c.hueSaturation {
            var ranges: [String: Any] = [:]
            for (r, v) in hs.shifts where !v.isZero { ranges[r.rawValue] = ["hue": v.hue, "saturation": v.saturation, "lightness": v.lightness] }
            d["hue_saturation"] = ["on": hs.on, "ranges": ranges] as [String: Any]
        }
        if let lv = c.levels { d["levels"] = ["on": lv.on, "black": lv.black, "white": lv.white, "midtones": (lv.midPoint * 10).rounded() / 10] as [String: Any] }
        if let e = c.voiceIsolation { d["voice_isolation"] = ["on": e.on, "amount": e.amount] as [String: Any] }
        if let k = c.greenScreen {
            d["green_screen"] = ["on": k.on, "screen": k.blue ? "blue" : "green", "threshold": round3(k.threshold), "feather": round3(k.feather)] as [String: Any]
        }
        if let st = c.stylize {
            d["stylize"] = ["on": st.on, "vignette": st.vignette, "grain": st.grain, "chroma": st.aberration, "pixelate": st.pixelate,
                            "glitch": st.glitch, "mirror": st.mirror.rawValue] as [String: Any]
        }
        if let list = c.fx, !list.isEmpty {
            d["fx"] = list.map { ["kind": $0.kind, "on": $0.on, "values": $0.values] as [String: Any] }
        }
        if let b = c.blend, b != .normal { d["blend"] = b.rawValue }
        if let sp = c.particles {
            d["particles"] = ["sprite": sp.sprite.rawValue, "rate": sp.rate, "life": sp.life, "speed": round3(sp.speed * 100), "angle": sp.angle,
                              "spread": sp.spread, "gravity": round3(sp.gravity * 100), "size": round3(sp.size * 100), "size_end": round3(sp.sizeEnd * 100),
                              "x": round3(sp.x * 100), "y": round3(sp.y * 100), "width": round3(sp.width * 100), "fade_color": sp.fadeColor,
                              "prewarm": sp.prewarm, "seed": sp.seed] as [String: Any]
        }
        if let a = c.text.animation, c.kind == .text {
            d["animation"] = ["preset": a.preset.rawValue, "by": a.unit.rawValue, "duration": a.duration, "delay": a.stagger,
                              "distance": a.distance, "out": a.animateOut] as [String: Any]
        }
        if let sh = c.shape {
            d["shape"] = ["kind": sh.kind.rawValue, "width": round3(sh.width * 100), "height": round3(sh.height * 100), "corner": sh.corner,
                          "points": sh.points, "inner": sh.inner, "outline": sh.outline] as [String: Any]
        }
        if let a = c.anim, !a.isEmpty {
            var out: [[String: Any]] = []
            for (key, tr) in a.tracks.sorted(by: { $0.key < $1.key }) where !tr.isEmpty {
                var name = key
                if key.hasPrefix("fx."), let inst = (c.fx ?? []).first(where: { key.hasPrefix("fx.\($0.id.uuidString).") }) {
                    name = "fx:" + inst.kind + "." + key.dropFirst("fx.\(inst.id.uuidString).".count)
                }
                out.append(["property": name,
                            "keys": tr.keys.map { ["time": round3(c.start + $0.t), "value": round3($0.v), "ease": $0.ease.rawValue] as [String: Any] }])
            }
            d["keyframes"] = out
        }
        if let s = c.dropShadow {
            d["drop_shadow"] = ["on": s.on, "color": hex(s.color), "opacity": round3(s.opacity), "blur": round3(s.blur), "distance": round3(s.distance)] as [String: Any]
        }
        if let g = c.grade {
            var gd: [String: Any] = [:]
            if let look = g.look { gd["look"] = g.lookLabel; if look != g.lookLabel { gd["look_file"] = look } }
            if g.lookIntensity != 1 { gd["look_intensity"] = g.lookIntensity }
            if g.off { gd["enabled"] = false }
            for (k, v) in [("exposure", g.exposure), ("contrast", g.contrast), ("saturation", g.saturation), ("temperature", g.temperature), ("tint", g.tint),
                           ("shadows_level", g.shadowsLevel), ("midtones_level", g.midtonesLevel), ("highlights_level", g.highlightsLevel)] where v != 0 {
                gd[k] = round3(v)
            }
            d["grade"] = gd
        }
        return d
    }

    /// A new empty track with a known id, so the same edit makes the same track when it's played back.
    private static func addTrackEdit(_ kind: TrackKind, id: UUID) -> MagicEdit {
        .change(nil, kind == .video ? "Add video track" : "Add audio track") { proj in
            var t = Track(kind: kind)
            t.id = id
            if kind == .video { proj.videoTracks.append(t) } else { proj.audioTracks.append(t) }
        }
    }

    /// Lo que la vista previa pide al disco y lo que el disco da: el mismo veredicto que muestra el visor.
    private static func previewJSON(_ p: Project, useProxies: Bool) -> Any {
        guard let r = PreviewLoad.measure(p, useProxies: useProxies) else { return NSNull() }
        return ["required_mbps": (r.required * 10).rounded() / 10, "available_mbps": (r.available * 10).rounded() / 10,
                "volume": r.volume, "slow": r.slow, "summary": r.summary] as [String: Any]
    }

    private static func projectJSON(_ p: Project, title: String, playhead: Double, useProxies: Bool) -> [String: Any] {
        let tracks = p.videoTracks.enumerated().reversed().map { i, t in
            ["name": "V\(i + 1)", "kind": "video", "hidden": t.hidden, "locked": t.locked] as [String: Any]
        } + p.audioTracks.enumerated().map { i, t in
            ["name": "A\(i + 1)", "kind": "audio", "muted": t.muted, "solo": t.solo, "locked": t.locked, "gain_db": t.gainDB,
             "duck_under": t.duckUnder.flatMap { u in p.audioTracks.firstIndex { $0.id == u }.map { "A\($0 + 1)" } } ?? "", "duck_db": t.duckDB] as [String: Any]
        }
        let clips = p.clips.sorted {
            (trackName($0.trackID, p), $0.start) < (trackName($1.trackID, p), $1.start)
        }.map { clipJSON($0, p) }
        return [
            "name": title,
            "sequence": ["width": p.width, "height": p.height, "fps": p.fps, "hdr": p.isHDR, "duration": round3(p.duration),
                         "motion_blur": motionBlurJSON(p.motionBlur ?? MotionBlur(enabled: false))],
            "playhead": round3(playhead),
            "preview": previewJSON(p, useProxies: useProxies),
            "tracks": tracks,
            "clips": clips,
            "markers": p.markerList.map { ["id": $0.id.uuidString, "time": round3($0.time), "name": $0.name, "color": $0.tint.rawValue] },
            "in_out": p.playRange.map { ["in": round3($0.start), "out": round3($0.end)] } ?? NSNull(),
            "captions": p.captions.map { c in
                ["hidden": c.hidden, "size": c.style.size, "position": c.style.y, "highlight": c.style.highlight,
                 "clip_ids": p.captionedClips.map(\.id.uuidString)] as [String: Any]
            } ?? NSNull(),
        ]
    }

    /// The caption track and its captions, as set_captions returns them.
    @MainActor private static func captionsJSON(_ p: Project, _ model: EditorModel) -> Any {
        guard let track = p.captions else { return NSNull() }
        let blocks = CaptionLayout.blocks(p) { model.media.transcript($0.id) }
        return ["hidden": track.hidden, "size": track.style.size, "position": track.style.y, "highlight": track.style.highlight,
                "clip_ids": p.captionedClips.map(\.id.uuidString),
                "count": blocks.count,
                "captions": blocks.prefix(60).map { ["start": round3($0.start), "end": round3($0.end), "text": $0.text] }] as [String: Any]
    }
}

// MARK: - Delivering, finding, marking, framing, and the rest

extension MCPTools {
    static var moreDefinitions: [[String: Any]] {
        [
            tool("export", "Export", "Exports the cut to a file or image sequence, in the background (export_status says how it's going, or set wait). Saved in the folder the person last exported to (else beside the project, else Movies); never over an existing file. Not available while making a Magic edit.",
                 ["name": str("File name, without extension (default: the project's)."),
                  "format": ["type": "string", "enum": ["mp4", "mov", "mkv", "webm", "gif", "apng", "png_sequence", "exr_sequence", "wav", "m4a", "mp3", "flac", "fcpxml", "video", "audio"], "description": "Output format/container (default mp4)."],
                  "shape": ["type": "string", "enum": ["original", "vertical", "square", "portrait"], "description": "original is the sequence's own shape; vertical 9:16, square 1:1 and portrait 4:5 crop it."],
                  "height": ["type": "integer", "description": "Output height in pixels (for vertical, square and portrait: the short side), e.g. 720, 1080, 2160. Default: the sequence's."],
                  "codec": ["type": "string", "enum": ["h264", "hevc", "hevc_alpha", "prores4444", "prores4444xq", "prores422hq", "prores422", "prores422lt", "prores422proxy", "dnxhr_hqx", "dnxhr_hq", "dnxhr_sq", "qtrle", "cineform", "utvideo", "ffv1", "vp9", "av1"], "description": "Video codec (must match the chosen container; see list_export_formats)."],
                  "alpha": ["type": "boolean", "description": "Export with transparent background & alpha channel when supported (ProRes 4444/XQ, HEVC Alpha, QT Animation RLE, CineForm, UtVideo, FFV1, VP9, GIF, APNG, PNG/EXR sequence)."],
                  "quality": ["type": "string", "enum": ["high", "web"]],
                  "include_audio": ["type": "boolean", "description": "Default true."],
                  "loudness": num("Target loudness in LUFS: -14 for YouTube and social, -16 for podcasts, -23 for broadcast. Peaks are limited to −1 dBTP, as Premiere does; the result says the loudness reached. Leave out to keep the levels."),
                  "range_only": ["type": "boolean", "description": "Just the in/out range (see set_in_out)."],
                  "reframe_x": num("For a crop: which part to keep, 0 (left) to 1 (right). Default 0.5."),
                  "reframe_y": num("For a crop: 0 (top) to 1 (bottom). Default 0.5."),
                  "wait": ["type": "boolean", "description": "Wait until it's done (up to about 4 minutes) instead of returning straight away."]]),
            tool("export_status", "Export status", "Exports started from MogaVideoEdit (by anyone): their files and whether they're waiting, running, done or failed.", readOnly: true),
            tool("search_media", "Search media", "Finds library items by what they show (people, places, things: \"beach\", \"dog\", \"car at night\") and/or what's said in them, with the times in each file. Much quicker than looking at or transcribing each one. Seen and heard on this Mac in the background after import, so a new file may not be searchable yet.",
                 ["shows": str("Words for what's in the shot; every word has to match."), "said": str("Words someone says, in order.")], readOnly: true),
            tool("set_marker", "Set marker", "Adds a marker on the timeline, or changes one (give marker_id, from get_project). Use markers when asked to mark moments (beats, highlights, places to cut).",
                 ["marker_id": str("To change an existing marker."), "time": num("Timeline seconds (needed for a new marker)."), "name": str("What to call it."),
                  "color": ["type": "string", "enum": Marker.Tint.allCases.map(\.rawValue)]]),
            tool("delete_markers", "Delete markers", "Removes markers.", ["marker_ids": ["type": "array", "items": ["type": "string"]], "all": ["type": "boolean", "description": "Remove every marker."]]),
            tool("set_in_out", "Set in and out", "The in/out range: what Loop plays and what export can be limited to (range_only).",
                 ["in": num("Timeline seconds."), "out": num("Timeline seconds."), "clear": ["type": "boolean", "description": "Remove the range."]]),
            tool("set_effects", "Hue/saturation, levels, mask, green screen, stylize and voice isolation",
                 "Effects on a video, photo or solid, and Voice Isolation on sound. voice_isolation (a sound clip, or a video's linked sound): as Final Cut's, keeps the voice and takes out everything else (noise, room, music); amount (0...100, default 100: all of it out); it's made in the background the first time. hue_saturation (video and photos): Photoshop's Hue/Saturation, for all colors (range master) or one range of them. levels (video and photos): black and white points, 0...255. mask: a rectangle on the clip's picture (before set_transform moves and scales it, so it goes with it), corners 100 for fully round (a circle when square), a shadow under it; a rounded mask with a shadow plus a smaller scale makes a picture-in-picture. green_screen: takes the green (or blue) screen out of the picture, showing what's on the tracks below. stylize (video, photos and solids): vignette, film grain, chroma (red/blue split), pixelate and glitch (each 0...100, 0 off) and mirror (none, left or top: that half is reflected over the other). Give an object to add or change one (leave out what shouldn't change); {\"remove\": true} takes it off.",
                 ["clip_id": str("A video, photo or solid clip's id."),
                  "hue_saturation": ["type": "object", "description": "remove (true takes it off), on (boolean), range (master, reds, yellows, greens, cyans, blues or magentas; default master), hue (degrees, -180...180), saturation (-100...100), lightness (-100...100). Each range keeps its own values."],
                  "levels": ["type": "object", "description": "remove (true takes it off), on (boolean), black (0...254: this and darker becomes black), white (1...255: this and brighter becomes white), midtones (on the same 0...255 scale, between black and white: halfway leaves the midtones, nearer black brightens them, nearer white darkens them; it keeps them in proportion if black or white move after). Give black and white first when changing them too."],
                  "mask": ["type": "object", "description": "remove (true takes it off), on (boolean), x and y (its centre, 0...1 from the top left of the frame), width and height (0...1 of the frame), corners (0...100, 100 fully round), feather (soft edge, points for a 1080-pixel-tall frame, 0...200), shadow (0...100, a soft shadow under it; 0 none)."],
                  "vector_masks": ["type": "array", "items": ["type": "object"], "description": "Vector masks & After Effects Pen Tool shapes/strokes (open or closed Bézier paths). An entry without index adds one; with index (0...n-1) edits it; {index: 0, remove: true} removes it. Fields: shape (rectangle, ellipse, star, polygon or freeform), mode (add, subtract, intersect, difference), x, y, width, height, corner (0...100), points (3...12), inner (10...90), feather (0...200), expansion (-100...100), opacity (0...100), inverted (bool), offset_x, offset_y, closed (bool: false for open Pen Tool lines/curves), stroke_width (0...200 px), stroke_color (#RRGGBB or null to inherit clip), stroke_opacity (0...100), fill_enabled (bool), stroke_cap (round, butt, square), stroke_join (round, miter, bevel), miter_limit (1...20), dash_length (0...200 px), dash_gap (0...200 px), dash_offset (px), trim_start (0...100%), trim_end (0...100%), trim_offset (deg), taper_start_length (0...100%), taper_end_length (0...100%), taper_start_width (0...100%), taper_end_width (0...100%), wave_amount (0...100%), wave_length (4...300 px), wave_phase (deg), brush_hardness (0...100%), paint_style (reveal, onOriginal, onTransparent), vertices ([{x, y, in_x, in_y, out_x, out_y}] in 0...1 frame coords). Keyframeable via set_keyframes: vmask.<i>.strokeWidth, strokeOpacity, trimStart, trimEnd, trimOffset, dashOffset, wavePhase."],
                  "green_screen": ["type": "object", "description": "remove (true takes it off), on (boolean), screen (green or blue), threshold (0...100, how much goes; default 40), feather (0...100, how soft the edge; default 10)."],
                  "fx": ["type": "object", "description": "Catalogue effects, one entry per kind: {\"glow\": {\"intensity\": 80}, \"invert\": {\"remove\": true}}. Each takes remove (true), on (boolean), amount (0...100, how much of the effect shows; default 100) and its own controls. Kinds and controls (each 0...100 unless noted): \(FXLibrary.all.map { d in d.kind + " (" + (d.params.map { $0.key + ($0.range.lowerBound < 0 || $0.range.upperBound > 100 ? " \(Int($0.range.lowerBound))...\(Int($0.range.upperBound))" : "") }.joined(separator: ", ")) + ")" }.joined(separator: "; "))."],
                  "particles": ["type": "object", "description": "For a solid: make it a particle emitter, or change it ({remove: true} to make it a plain card). Fields: sprite (soft, dot, spark, square), rate (per second), life (seconds), speed (0-150), angle (degrees, 0 is up), spread (degrees), gravity (-150...150), size (percent of the short side), size_end (percent), x, y (percent from the top-left), width (percent), end_color (hex), fade_color (bool), prewarm (bool), seed. The solid's colour is the birth colour. Or preset: sparks, snow, embers, fireflies, stars, confetti."],
                  "shape": ["type": "object", "description": "For a solid: change its vector shape (or {remove: true} to make it a full-frame card again): {kind: rectangle, ellipse, triangle, polygon or star; width and height (percent of the frame's shorter side, 2...300); corner (rectangle, 0...100); points (polygon sides or star points, 3...12); inner (star, 10...90); outline (pixels on a 1080-high frame, 0...60); outline_color (hex)}. The solid's color is the fill."],
                  "blend": ["type": "string", "description": "How the clip mixes with the tracks below it: \(BlendMode.allCases.map(\.rawValue).joined(separator: ", ")). normal takes it off. It only shows with something underneath (put the clip on V2 or higher)."],
                  "keyframes": ["type": "array", "items": ["type": "object"], "description": "Animation by keyframes: a list of {property, time, value, ease} (set a key), {property, time, remove: true} (take one off) or {property, clear: true} (no longer animated). property: x, y (percent of the frame from the centre, positive y down), scale (percent, 100 = fitted), rotation (degrees, clockwise), opacity (0...100), or fx:<kind>.<control> for an added effect's control (e.g. fx:glow.intensity). time is on the timeline, in seconds, inside the clip. ease (curve to the next key): linear, easeIn, easeOut, easeInOut (default) or hold. Position and Scale keys take over from set_transform and its zoom."],
                  "stylize": ["type": "object", "description": "remove (true takes it off), on (boolean), vignette, grain, chroma, pixelate, glitch (0...100 each; 0 off), mirror (none, left or top). Leave out what shouldn't change."],
                  "drop_shadow": ["type": "object", "description": "A soft shadow under the clip's picture, as the Inspector's Drop Shadow does: remove (true takes it off), on (boolean), color (hex), opacity (0...1, how strong it is; default 0.6), blur (0...120, softness in points for a 1080-pixel-tall frame) and distance (0...120, how far down, in the same points). The same values get_project reports for the clip's drop_shadow. Leave out what shouldn't change."],
                  "voice_isolation": ["type": "object", "description": "remove (true takes it off), on (boolean), amount (0...100: how much of everything but the voice is taken out; default 100)."]],
                 required: ["clip_id"]),
            tool("set_transform", "Position, scale and zoom", "Moves and scales a video, photo or solid in the frame, for reframing (keeping a subject in a vertical crop, a picture-in-picture). With zoom, it animates over the clip between the full frame and this scale and framing: pushing in on a moment, or following the action in a screen recording. A title's place is set with set_title_style.",
                 ["clip_id": str("A clip's id."), "scale": num("1 fits the frame; 2 is twice as big (0.05...10). With zoom, how far in it goes (default 2)."),
                  "x": num("Offset of its centre across, as a fraction of the frame's width (0 is centred, 0.5 is the right edge)."),
                  "y": num("Offset down, as a fraction of the frame's height (0 is centred, positive is lower)."),
                  "anchor_x": num("Pivot of Scale and Rotation, from the clip's centre as a fraction of the frame width (0 = centre; 0.5 = right edge of a fitted clip). Moves nothing by itself unless the clip is scaled or turned; use motion_anchor to keep the picture still."),
                  "anchor_y": num("Pivot, from the clip's centre as a fraction of the frame height (positive is down)."),
                  "focus_x": num("Instead of x: the point to frame, across the picture (0 left edge, 0.5 centre, 1 right edge). Scaled up, the picture is placed so that point is centred, as near as its edges allow."),
                  "focus_y": num("Instead of y: the point to frame, down the picture (0 top, 0.5 centre, 1 bottom)."),
                  "zoom": ["type": "string", "enum": ["in", "in_out", "out", "off"], "description": "Animate: in (zoom_from/full frame to this framing), in_out (in, hold, back out at the end), out (from this framing back to zoom_from/full frame), or off (stay at this framing)."],
                  "zoom_from": num("Starting scale when animating zoom (default 1.0, full frame)."),
                  "zoom_seconds": num("How long each move takes (default a quarter of the clip, 0.5 to 2 seconds)."),
                  "zoom_start": num("Seconds into the clip when the move starts: for in and in_out, when it starts moving in (default 0); for out, when it starts moving out (default so it ends with the clip)."),
                  "zoom_smooth": ["type": "boolean", "description": "Eased in and out (the default), or false for an even pace."],
                  "x_move": ["type": "string", "enum": ["in", "in_out", "out", "off"], "description": "Animate X (pan): in (x_from to x), in_out (move and back), out (x back to x_from), or off."],
                  "x_from": num("Starting X offset when animating X (same units as x; default 0). Passing x_from without x_move enables a full-clip linear/eased pan."),
                  "from_focus_x": num("Instead of x_from: starting focus point across the picture (0 left, 0.5 centre, 1 right)."),
                  "x_seconds": num("Duration of the X move in seconds (defaults to the full clip when x_from is given, or a quarter of the clip)."),
                  "x_start": num("Seconds into the clip when the X move starts."),
                  "x_smooth": ["type": "boolean", "description": "Eased X move (default true), or false for constant-speed linear pan."],
                  "y_move": ["type": "string", "enum": ["in", "in_out", "out", "off"], "description": "Animate Y (tilt): in (y_from to y), in_out (move and back), out (y back to y_from), or off."],
                  "y_from": num("Starting Y offset when animating Y (same units as y; default 0). Passing y_from without y_move enables a full-clip pan/tilt."),
                  "from_focus_y": num("Instead of y_from: starting focus point down the picture (0 top, 0.5 centre, 1 bottom)."),
                  "y_seconds": num("Duration of the Y move in seconds."),
                  "y_start": num("Seconds into the clip when the Y move starts."),
                  "y_smooth": ["type": "boolean", "description": "Eased Y move (default true), or false for constant-speed linear motion."],
                  "motion_blur": ["type": "boolean", "description": "The layer's motion blur switch (After Effects): blurs its own movement (animated transform, parent, 3D camera, animated masks and trim paths), not what moves inside the footage. Works on video, photo, solid, shape, title, pre-comp and 3D model clips. Shutter settings are in set_sequence."],
                  "is_3d": ["type": "boolean", "description": "Put the clip in 3D space. With the sequence's camera or a 3D camera layer on, it is drawn in perspective."],
                  "pos_z": num("Depth in 3D, in pixels of the frame (0 is at the camera's plane, positive is farther)."),
                  "rot_x": num("Rotation around the horizontal axis, in degrees (tilting the top toward or away from the camera)."),
                  "rot_y": num("Rotation around the vertical axis, in degrees (turning the clip to one side)."),
                  "anchor_z": num("The pivot of the 3D rotation, in pixels of the frame."),
                  "extrusion_depth": num("For 3D titles, shapes (add_shape) and still-image logos: real 3D extrusion depth in pixels (0...160). The picture stays on the front face and its outline becomes the sides."),
                  "casts_shadows": ["type": "boolean", "description": "Whether this 3D layer casts shadows onto other 3D layers."],
                  "accepts_lights": ["type": "boolean", "description": "Whether this 3D layer is shaded by 3D lights."],
                  "mat_ambient": num("3D Material Ambient response (0...2, default 1)."),
                  "mat_diffuse": num("3D Material Diffuse response (0...2, default 1)."),
                  "mat_specular": num("3D Material Specular response (0...2, default 1)."),
                  "mat_shininess": num("3D Material Shininess multiplier (0.1...3, default 1)."),
                  "mat_metal": num("PBR metalness 0...1. Setting this or mat_rough makes extruded titles, shapes, logos and primitives physically based, reflecting the studio environment."),
                  "mat_rough": num("PBR roughness 0.02...1 (0.02 mirror, 1 matte; default 0.35)."),
                  "reset": ["type": "boolean", "description": "Back to fitted and centred, with no zoom or position animation."]],
                 required: ["clip_id"]),
            tool("set_camera", "Camera", "Configures the sequence's 3D camera, or an animatable 3D Camera layer on the timeline when clip_id is given.",
                 ["clip_id": str("Optional: id of a .camera layer on the timeline. Omit to edit the sequence's global 3D camera."),
                  "enabled": ["type": "boolean", "description": "Turn the camera on (off: everything stays flat)."],
                  "two_node": ["type": "boolean", "description": "true = Two-Node camera (aims at Point of Interest); false = One-Node camera (free rotation)."],
                  "lens_mm": num("36mm full-frame focal length preset in mm (e.g. 15, 24, 35, 50, 80, 135). Computes matching vertical FOV."),
                  "auto_focus_poi": ["type": "boolean", "description": "Keep DoF focus distance locked to the Point of Interest."],
                  "parent_id": str("Parent clip id (e.g. a Null 3D) or empty string to unparent."),
                  "pos_x": num("Camera position across, in pixels of the frame (0 is the centre)."),
                  "pos_y": num("Camera position down, in pixels of the frame (0 is the centre)."),
                  "pos_z": num("Camera position in depth, in pixels (negative is in front of the frame; -1000 is the default)."),
                  "poi_x": num("The point it looks at, across (0 is the centre)."),
                  "poi_y": num("The point it looks at, down (0 is the centre)."),
                  "poi_z": num("The point it looks at, in depth."),
                  "rot_x": num("Rotation around the horizontal axis, in degrees."),
                  "rot_y": num("Rotation around the vertical axis, in degrees."),
                  "rot_z": num("Rotation around the axis pointing at the viewer, in degrees."),
                  "fov": num("Vertical field of view, in degrees (5...160; default 50)."),
                  "dof": ["type": "boolean", "description": "Depth of field: 3D clips are blurred by how far they are from the focus plane."],
                  "dof_focus": num("Distance to the focused plane, in pixels (default 1000)."),
                  "dof_aperture": num("Aperture diameter, in pixels (default 25)."),
                  "bloom": num("3D engine bloom on the bright parts, 0...100 (0 = off)."),
                  "bloom_threshold": num("Brightness bloom starts at, 0...100 (default 70)."),
                  "ambient_occlusion": num("3D engine ambient occlusion in the creases and contacts, 0...100 (0 = off)."),
                  "dof_blur": num("How much blur at that distance, in percent (default 100)."),
                  "iris_sides": ["type": "integer", "description": "The aperture's shape: 0 is a disc, 3 to 10 is a polygon with that many sides."],
                  "iris_rotation": num("The polygon's rotation, in degrees.")],
                 required: []),
            tool("add_camera_layer", "Add 3D Camera layer", "Adds an After Effects-style animatable 3D Camera layer onto the timeline.",
                 ["lens_mm": num("Focal length in mm (15, 24, 35, 50, 80, 135; default 50)."),
                  "two_node": ["type": "boolean", "description": "Default true (Two-Node camera aiming at POI)."],
                  "start": num("Timeline start seconds (default: playhead)."),
                  "duration": num("Duration in seconds (default: sequence length or 5s).")],
                 required: []),
            tool("add_light_layer", "Add 3D Light layer", "Adds an After Effects-style animatable 3D Light layer (point, spot, directional or ambient) onto the timeline.",
                 ["light_type": ["type": "string", "enum": ["point", "spot", "directional", "ambient"], "description": "Light type (default point)."],
                  "color": str("Hex RGB color, e.g. #FFFFFF."),
                  "intensity": num("Intensity in percent (0...500; default 100)."),
                  "casts_shadows": ["type": "boolean", "description": "Whether this light casts shadows in the unified 3D scene."],
                  "start": num("Timeline start seconds (default: playhead)."),
                  "duration": num("Duration in seconds (default: sequence length or 5s).")],
                 required: []),
            tool("add_null_3d", "Add 3D Null Object", "Adds an invisible 3D Null Object layer on the timeline for parenting groups of layers, cameras or lights.",
                 ["start": num("Timeline start seconds (default: playhead)."),
                  "duration": num("Duration in seconds (default: sequence length or 5s).")],
                 required: []),
            tool("align_clips", "Align clips", "Aligns one or more clips inside the frame or Title Safe 80% area (After Effects / Premiere Align panel).",
                 ["clip_ids": ["type": "array", "items": ["type": "string"], "description": "Clip ids to align."],
                  "alignment": ["type": "string", "enum": ["left", "center_h", "right", "top", "center_v", "bottom", "center_frame"], "description": "Where to align each clip."],
                  "to_safe_margin": ["type": "boolean", "description": "true aligns to the 80% Title Safe box; false (default) aligns to the full frame."]],
                 required: ["clip_ids", "alignment"]),
            tool("distribute_clips", "Distribute clips", "Evenly distributes 3 or more clips horizontally or vertically.",
                 ["clip_ids": ["type": "array", "items": ["type": "string"], "description": "At least 3 clip ids to distribute."],
                  "axis": ["type": "string", "enum": ["horizontal", "vertical"], "description": "Distribution axis."]],
                 required: ["clip_ids", "axis"]),
            tool("set_keyframes", "Set universal keyframes", "Adds, removes or clears keyframes on ANY animatable property of any clip (Transform, 3D, Material Options, Color, Mask, Vector Mask, Green Screen, Stylize, Drop Shadow, Camera 3D, Light 3D, or any FX parameter).",
                 ["clip_id": str("The clip's id (video, photo, solid, title, 3D model, camera or light)."),
                  "keyframes": ["type": "array", "items": ["type": "object"], "description": "List of {property, time, value, ease} (set), {property, time, remove: true} (remove one key) or {property, clear: true} (clear track). property can be any raw key: x, y, posZ, scale, rotX, rotY, rotation, opacity, exposure, contrast, saturation, color.temp, color.tint, 3d.extrusion, 3d.ambient, 3d.diffuse, 3d.specular, 3d.shininess, mask.corners, mask.feather, mask.shadow, mask.rotation, vmask.<idx>.feather|expansion|opacity|offsetX|offsetY, key.threshold, key.feather, stylize.vignette|grain|aberration|pixelate|glitch, shadow.opacity|blur|distance, cam.posX|posY|posZ|poiX|poiY|poiZ|rotX|rotY|rotZ|fov|dofFocus|dofAperture, light.posX|posY|posZ|intensity|ambient|specular|coneAngle|coneFeather|targetX|targetY|targetZ, or fx:<kind>.<param>."]],
                 required: ["clip_id", "keyframes"]),
            tool("set_title_style", "Title style", "A title's words and look. Leave out what shouldn't change.",
                 ["clip_id": str("A title clip's id."), "text": str("The words."), "font": str("A font family installed on this Mac, or \"System\"."),
                  "size": num("Points, for a 1080-pixel-tall frame (12...600; default 110)."), "bold": ["type": "boolean"],
                  "color": str("Hex, like #FFFFFF."), "x": num("Its centre across, 0 (left) to 1 (right)."), "y": num("Its centre down, 0 (top) to 1 (bottom)."),
                  "outline": ["type": "boolean", "description": "An outline round the letters, on or off."],
                  "outline_color": str("Hex, like #000000 (turns the outline on)."),
                  "outline_width": num("Points, for a 1080-pixel-tall frame (1...40; default 6; turns the outline on)."),
                  "shadow": ["type": "boolean", "description": "A soft drop shadow, on or off (helps light text over bright footage)."],
                  "shadow_color": str("Hex (default #000000; turns the shadow on)."),
                  "shadow_opacity": num("0...1 (default 0.6; turns the shadow on)."),
                  "shadow_blur": num("Softness in points, for a 1080-pixel-tall frame (0...60; default 14; turns the shadow on)."),
                  "shadow_distance": num("How far down, in points for a 1080-pixel-tall frame (0...60; default 5; turns the shadow on)."),
                  "animation": ["type": "object", "description": "Animate the title in (and out) by letters, words or lines: {preset: fade|rise|drop|slide|pop|typewriter or none to remove, by: character|word|line, duration (s each piece takes), delay (s between pieces), distance (points, for rise/drop/slide), out (bool: also animate out at the end)}."]],
                 required: ["clip_id"]),
            tool("freeze_frame", "Freeze frame", "Holds one frame of a video clip: the clip is cut there, the held frame goes in, and what follows on its tracks moves along to make room.",
                 ["clip_id": str("A video clip's id."), "at": num("Timeline time inside the clip (default: its middle)."), "seconds": num("How long to hold (default 2).")],
                 required: ["clip_id"]),
            tool("reverse_clip", "Reverse", "Plays a clip (and its linked sound) backwards; again plays it forwards.", ["clip_id": str("A clip's id.")], required: ["clip_id"]),
            tool("detach_audio", "Detach audio", "Unlinks a video from its sound, so each can be moved, trimmed or deleted on its own.", ["clip_id": str("The video's or its sound's id.")], required: ["clip_id"]),
            tool("duplicate_clip", "Duplicate clip", "Copies a clip (and anything linked to it) to another time.",
                 ["clip_id": str("A clip's id."), "start": num("Where the copy starts (default: straight after the clip).")], required: ["clip_id"]),
            tool("set_track", "Set track", "A track's switches and level.",
                 ["track": str("V1, V2… or A1, A2…"), "hidden": ["type": "boolean", "description": "Video tracks."], "muted": ["type": "boolean", "description": "Audio tracks."],
                  "solo": ["type": "boolean", "description": "Audio tracks."], "locked": ["type": "boolean"], "gain_db": num("Audio tracks, -60...12."), "duck_under": str("Audio tracks: turn this one down while that audio track (A1…) has sound; empty stops it."), "duck_db": num("How far down, in dB (negative).")],
                 required: ["track"]),
            tool("add_solid", "Add solid", "Adds a solid color (a background, a flash, a color card).",
                 ["color": str("Hex, like #000000 (default black)."), "start": num("Default 0."), "duration": num("Default 3."), "track": str("A video track (default: one that's free there)."),
                  "particles": ["type": "object", "description": "Makes it a particle emitter instead of a full-frame card (same fields as set_effects particles, or just {preset: sparks|snow|embers|fireflies|stars|confetti}). The colour is the birth colour."],
                  "shape": ["type": "object", "description": "Makes it a vector shape instead of a full-frame card: {kind: rectangle, ellipse, triangle, polygon or star; width and height (percent of the frame's shorter side, 2...300); corner (rectangle, 0...100); points (polygon sides or star points, 3...12); inner (star, 10...90); outline (pixels on a 1080-high frame, 0...60); outline_color (hex)}. The solid's color is the fill."]]),
            tool("set_solid_color", "Solid color", "Changes a solid's color.", ["clip_id": str("A solid's id."), "color": str("Hex, like #1A1A1A.")], required: ["clip_id", "color"]),
            tool("set_track_target", "Set track target", "Puts the target of the point tracker on a spot of the clip's picture (0...1 across and down, the same numbers the viewer uses), so the tracker can follow it.",
                 ["clip_id": str("A video clip's id."),
                  "x": num("Where across the picture the target is (0 left edge, 0.5 centre, 1 right edge)."),
                  "y": num("Where down the picture the target is (0 top, 0.5 centre, 1 bottom)."),
                  "size": num("How big the target box is, as a fraction of the picture's height (3...50, default 12).")],
                 required: ["clip_id", "x", "y"]),
            tool("track_point", "Track a point", "Follows the target of the point tracker through the clip and saves where it went. The clip needs a target first (set_track_target).",
                 ["clip_id": str("A video clip's id.")], required: ["clip_id"]),
            tool("analyze_camera", "Analyze camera", "Measures the camera's movement over a video clip — position, rotation and scale — by registering every frame against the first one. Needs a shot with visible detail: a flat or empty picture can't be registered. The result is stored on the clip; apply_camera_track turns it into keys.",
                 ["clip_id": str("A video clip's id.")], required: ["clip_id"]),
            tool("apply_camera_track", "Stabilize or attach", "Turns an analysed clip into keys: with stabilize, the clip's own motion is cancelled (position, rotation and scale); without it, the movement is copied onto the clips named in clip_ids, so they follow the shot.",
                 ["clip_id": str("The analysed clip's id."),
                  "stabilize": ["type": "boolean", "description": "true (default): cancel the motion on the analysed clip. false: copy it onto clip_ids."],
                  "clip_ids": ["type": "array", "items": ["type": "string"], "description": "Clips to attach the movement to (when stabilize is false)."]],
                 required: ["clip_id"]),
            tool("set_light", "Light", "Configures the sequence's 3D light, or an animatable 3D Light layer on the timeline when clip_id is given.",
                 ["clip_id": str("Optional: id of a .light layer on the timeline. Omit to edit the sequence's global 3D light."),
                  "enabled": ["type": "boolean", "description": "Turn the light on (off: the 3D clips are drawn without shading)."],
                  "light_type": ["type": "string", "enum": ["point", "spot", "directional", "ambient"], "description": "After Effects light type."],
                  "color": str("Hex RGB light color, e.g. #FFE4B5."),
                  "pos_x": num("Light position across, in pixels of the frame (0 is the centre)."),
                  "pos_y": num("Light position down, in pixels of the frame (0 is the centre)."),
                  "pos_z": num("Light position in depth, in pixels (negative is in front of the frame)."),
                  "target_x": num("Spot/directional light point of interest X."),
                  "target_y": num("Spot/directional light point of interest Y."),
                  "target_z": num("Spot/directional light point of interest Z."),
                  "intensity": num("How strong the light is in percent (0...500, default 100)."),
                  "ambient": num("The ambient light (0...100): the floor of the shading, so the dark side is not black."),
                  "specular": num("The specular highlight (0...200, default 25)."),
                  "shininess": num("How tight the highlight is (1...256; higher is smaller and brighter)."),
                  "cone_angle": num("Spot light cone angle in degrees (5...175)."),
                  "cone_feather": num("Spot light cone feather in percent (0...100)."),
                  "falloff": ["type": "string", "enum": ["none", "smooth", "inverseSquare"], "description": "Distance attenuation mode."],
                  "falloff_radius": num("Falloff radius in pixels."),
                  "falloff_distance": num("Falloff distance in pixels."),
                  "casts_shadows": ["type": "boolean", "description": "Enable cast shadows for this light."],
                  "shadow_darkness": num("Shadow darkness in percent (0...100)."),
                  "parent_id": str("Parent clip id (e.g. a Null 3D) or empty string to unparent.")],
                 required: []),
            tool("set_parent", "Set parent", "Parents a clip to another one: it inherits the other's transformation (where it is, how it scales, how it turns and how deep it is), measured in the parent's space. Like After Effects' Parent column. Leave parent_id out to take the parent away.",
                 ["clip_id": str("The child clip's id."),
                  "parent_id": str("The parent clip's id (leave it out to take the parent away).")],
                 required: ["clip_id"]),
            tool("remove_camera_track", "Remove camera analysis", "Throws away the camera analysis of a clip, as the Inspector's Remove button does. The keys already written stay where they are.",
                 ["clip_id": str("The analysed clip's id.")], required: ["clip_id"]),
            tool("list_effects", "List effects", "The effects set_effects can put on a clip: the kind (what its fx argument asks for), the name, the category and what it does.", readOnly: true),
            tool("list_shapes", "List shapes", "The vector shapes a solid can take (set_effects shape, add_solid shape): name, kind (rectangle, ellipse, triangle, polygon or star) and its measures — width and height as a percent of the frame's shorter side, corner 0...100, points 3...12, inner 10...90.",
                 readOnly: true),
            tool("list_text_presets", "List title animations", "The animations a title can have (set_title_style animation): the preset (fade, rise, drop, slide, pop, typewriter), what it's called and what it does. \"none\" takes the animation away.", readOnly: true),
            tool("list_particles", "List particle emitters", "The particle emitters a solid can have (set_effects particles, add_solid particles): name, sprite (soft, dot, spark or square) and its numbers — rate (per second), life (seconds), speed, angle (0 is up), spread, gravity, size and size_end (percent of the short side), x and y (percent from the top-left) and the colour they fade to.", readOnly: true),
            tool("list_transitions", "List transitions", "The transitions set_transition takes: the kind (dissolve, dipToBlack, wipe, linearWipe or blinds) and what it's called.", readOnly: true),
            tool("list_stylize", "List stylize looks", "The stylize looks: the six one-click styles of the Effects panel (kind \"style\") and the presets that set several at once (kind \"preset\"), each with the values it sets — vignette, grain, chromatic_aberration, pixelate and glitch (0...100) and mirror (none, left or top). In set_effects the chromatic aberration is called chroma.", readOnly: true),
            tool("list_blend_modes", "List blend modes", "The blend modes set_effects blend takes: the kind (normal, darken, multiply…) and what it's called.", readOnly: true),
            tool("list_export_formats", "List export formats and codecs", "All export formats/containers, extensions, available video/audio codecs and alpha channel support for the export tool.", readOnly: true),
            tool("get_ui", "Get the window", "What the window shows: panels, workspace preset, safe margins/guides, 3D viewport view, Pen Tool state, theme, selection, playhead, tabs and Magic status. preview_cache says which stretches of the timeline are already rendered for real-time playback (the green bar, in memory; disk_ranges is the blue bar, on disk).", readOnly: true),
            tool("set_ui", "Set the window", "Changes window state: left tab, workspace preset, safe margins/guides, 3D viewport camera view, Pen Tool, selection and time style. Doesn't touch the project.",
                 ["tab": str("The panel on the left: media, effects, textShape or color."),
                  "timeline_zoom": num("Timeline zoom in pixels per second, 0.05...2400."),
                  "zoom_to_fit": ["type": "boolean", "description": "Fit the whole sequence in the timeline."],
                  "thumbnails": ["type": "boolean", "description": "Filmstrips in video and photo clips."],
                  "snapping": ["type": "boolean"], "sticky_edges": ["type": "boolean"], "skimming": ["type": "boolean"],
                  "audio_scrubbing": ["type": "boolean", "description": "Hear sound while dragging the playhead."],
                  "viewer_fullscreen": ["type": "boolean", "description": "The viewer fills the screen."],
                  "show_library": ["type": "boolean", "description": "Whether the media library is open."],
                  "show_inspector": ["type": "boolean", "description": "Whether the inspector is open."],
                  "workspace_preset": str("Workspace layout preset: Editing, Motion / 3D, Color, Audio or Premiere Dual."),
                  "show_safe_margins": ["type": "boolean", "description": "Toggle Action Safe 90% & Title Safe 80% guides."],
                  "show_social_safe": ["type": "boolean", "description": "Toggle Social 9:16 Safe guide (Reels/TikTok/Shorts)."],
                  "show_thirds_grid": ["type": "boolean", "description": "Toggle 3x3 Rule of Thirds grid."],
                  "show_center_crosshair": ["type": "boolean", "description": "Toggle center crosshair."],
                  "viewport_3d_view": str("3D viewport view: active, customOrbit, front, top, left or right."),
                  "reset_3d_viewport": ["type": "boolean", "description": "Reset custom 3D orbit camera."],
                  "pen_tool": ["type": "boolean", "description": "Toggle interactive Bézier Pen Tool (G)."],
                  "preview_resolution": str("After Effects preview resolution: full, half, third or quarter (export always stays full)."),
                  "show_layer_controls": ["type": "boolean", "description": "Show or hide selected layer bounding box, handles and X/Y/Z axis gizmo."],
                  "show_transparency_grid": ["type": "boolean", "description": "Toggle Transparency Grid (alpha checkerboard canvas vs black background)."],
                  "show_home": ["type": "boolean", "description": "Show or hide the Project Home start screen (⌘⇧H)."],
                  "expanded_tracks": ["type": "array", "items": ["type": "string"], "description": "Video tracks whose After Effects Transform & Keyframes sub-rows are expanded (e.g. [\"V1\", \"V2\"]); pass [] to collapse all."],
                  "select": ["type": "array", "items": ["type": "string"], "description": "The ids of the clips to select (from get_project); an empty list selects nothing."],
                  "time_style": str("How times are shown: timecode or simple.")]),
            tool("new_project", "New project", "Starts an empty project in a new tab (optionally with custom width, height and fps preset). Not an undo step.",
                 ["width": ["type": "integer", "description": "Optional sequence width in pixels (e.g. 1920, 3840, 1080)."],
                  "height": ["type": "integer", "description": "Optional sequence height in pixels (e.g. 1080, 2160, 1920)."],
                  "fps": ["type": "number", "description": "Optional frame rate (e.g. 24, 30, 60)."]]),
            tool("open_project", "Open project", "Opens a project file (.mogaproj or legacy .room): in front if it's already open, else in the tab in front when that one is empty, else in a new tab.",
                 ["path": str("The full path of the project file to open.")], required: ["path"]),
            tool("save_project_as", "Save project as", "Saves the project to the given path (must end in .mogaproj or .room), overwriting a project that is already there. The project then opens from that file.",
                 ["path": str("The full path to save it to.")], required: ["path"]),
            tool("package_project", "Package project", "Collects the project file (.mogaproj) and only the media assets used on the timeline into a portable folder (Assets/ with relative paths).",
                 ["folder": str("The destination folder path where the packaged project and Assets/ will be saved.")], required: ["folder"]),
            tool("list_projects", "List projects", "The projects open in tabs (title, file, unsaved changes, clips) and the ones opened or saved recently.", readOnly: true),
            tool("close_project", "Close project", "Closes the project in front, leaving an empty one in its place. It refuses when there are unsaved changes: save it with save_project_as first, or pass discard to throw the changes away.",
                 ["discard": ["type": "boolean", "description": "Throw the unsaved changes away instead of refusing. Nobody is asked."]]),
            tool("clear_recents", "Clear recent projects", "Empties the Open Recent list (File › Open Recent › Clear Menu).", readOnly: false),
            tool("close_tab", "Close tab", "Closes a tab: the one in front, or another one by its number in list_projects. It refuses when that tab has unsaved changes: save it with save_project_as first, or pass discard to throw them away.",
                 ["index": ["type": "integer", "description": "Which tab to close, counting from 0 as list_projects does. The one in front if left out."],
                  "discard": ["type": "boolean", "description": "Throw the unsaved changes away instead of refusing. Nobody is asked."]]),
            tool("get_settings", "Get settings", "The app's settings: the theme, how times are shown, whether Magic is on and whether the agents' connection is on.", readOnly: true),
            tool("set_settings", "Set settings", "Changes the app's settings: the theme, how times are shown, whether Magic is on and whether the agents' connection is on. Leaves out what isn't given. Turning the agents off ends this very connection.",
                 ["theme": str("The theme: auto, moga, dark, grey, amber or light."),
                  "time_style": str("How times are shown: timecode or simple."),
                  "magic_enabled": ["type": "boolean", "description": "Whether Magic is on."],
                  "autosave": ["type": "boolean", "description": "Save projects automatically."],
                  "media_layout": str("Media library: thumbnails or list."),
                  "fcpxml_export": ["type": "boolean", "description": "Offer FCPXML in the export window."],
                  "play_from_skimmer": ["type": "boolean", "description": "Play starts where the pointer is skimming."],
                  "magic_show_work": ["type": "boolean", "description": "Show Magic at work."],
                  "speech_language": str("Language for captions and search, a locale from get_settings; empty is automatic."),
                  "agents_enabled": ["type": "boolean", "description": "Whether the agents' connection is on; false ends this very connection."]]),
            tool("magic", "Magic", "What Magic is doing: status says whether it's running, its stage and what it's up to; stop stops it (whatever it has done so far is put back). For a local automatic edit use auto_edit; Magic with AI asks the person in its window what to do.",
                 ["action": ["type": "string", "enum": ["status", "stop"]]], required: ["action"]),
            tool("precompose", "Pre-compose layers", "After Effects Pre-compose (⌘⌥P): moves the given clip_ids (or current selection) into a nested composition and replaces them with a single Pre-comp layer on the timeline.",
                 ["clip_ids": ["type": "array", "items": ["type": "string"], "description": "Optional clip UUIDs to pre-compose; omits to use the current timeline selection."],
                  "name": str("Optional name for the new pre-composition (e.g. 'Intro Badge').")]),
            tool("list_compositions", "List compositions", "Lists Main Comp and all nested compositions (Pre-comps) in the project, with id, name, clips count, duration and active flag.", readOnly: true),
            tool("switch_composition", "Switch or create composition", "Switches the timeline tab to 'main' (Main Comp) or to a composition by id or name; pass create: true to create and open a new empty composition.",
                 ["target": str("Composition id, name, or 'main' for Main Comp."),
                  "create": ["type": "boolean", "description": "If true, creates a new empty composition with `name` and opens it."],
                  "name": str("Name when creating a new composition.")]),
            tool("rename_composition", "Rename composition", "Renames a nested composition (Pre-comp). Main Comp can't be renamed. One undo step.",
                 ["target": str("Composition id or name."), "name": str("The new name.")], required: ["target", "name"]),
            tool("delete_composition", "Delete composition", "Deletes a nested composition and every Pre-comp layer that uses it, in all compositions. Main Comp can't be deleted; deleting the open one goes back to Main Comp. One undo step.",
                 ["target": str("Composition id or name.")], required: ["target"]),
            tool("reveal_properties", "Reveal layer properties", "Shows property rows under layers in the timeline, like After Effects' U, P, S, R and T keys. Changes only the view. Returns the tracks left showing rows.",
                 ["mode": ["type": "string", "enum": TrackReveal.Mode.allCases.map(\.rawValue) + ["none"], "description": "all, keyframed (U: only properties with keyframes), position, scale, rotation, opacity, or none to collapse."],
                  "clip_ids": ["type": "array", "items": ["type": "string"], "description": "Layers (clips) to act on; omit for the current selection, or every video track when nothing is selected."]], required: ["mode"]),
        ]
    }

    static func hex(_ c: RGBA) -> String {
        String(format: "#%02X%02X%02X", Int((c.r * 255).rounded()), Int((c.g * 255).rounded()), Int((c.b * 255).rounded()))
    }

    /// MOGA: lee el objeto `particles` de add_solid / set_effects sobre un emisor de partida.
    private static func particlesArg(_ o: [String: Any], base: ParticleSpec) throws -> ParticleSpec {
        var s = base
        if let n = o["preset"] as? String {
            guard let hit = ParticleSpec.presets.first(where: { $0.name.caseInsensitiveCompare(n) == .orderedSame }) else {
                throw MCPToolError("Particle presets: \(ParticleSpec.presets.map { $0.name.lowercased() }.joined(separator: ", ")).")
            }
            s = hit.spec
        }
        if let k = o["sprite"] as? String {
            guard let sprite = ParticleSpec.Sprite(rawValue: k.lowercased()) else {
                throw MCPToolError("Sprites: \(ParticleSpec.Sprite.allCases.map(\.rawValue).joined(separator: ", ")).")
            }
            s.sprite = sprite
        }
        if let v = double(o["rate"]) { s.rate = v.clamped(to: ParticleSpec.rateRange) }
        if let v = double(o["life"]) { s.life = v.clamped(to: ParticleSpec.lifeRange) }
        if let v = double(o["speed"]) { s.speed = v.clamped(to: 0...150) / 100 }
        if let v = double(o["angle"]) { s.angle = v.clamped(to: -180...180) }
        if let v = double(o["spread"]) { s.spread = v.clamped(to: 0...360) }
        if let v = double(o["gravity"]) { s.gravity = v.clamped(to: -150...150) / 100 }
        if let v = double(o["size"]) { s.size = v.clamped(to: 0.5...20) / 100 }
        if let v = double(o["size_end"]) { s.sizeEnd = v.clamped(to: 0...300) / 100 }
        if let v = double(o["x"]) { s.x = v.clamped(to: -10...110) / 100 }
        if let v = double(o["y"]) { s.y = v.clamped(to: -10...110) / 100 }
        if let v = double(o["width"]) { s.width = v.clamped(to: 0...120) / 100 }
        if let c = try colorArg(o["end_color"]) { s.endColor = c; s.fadeColor = true }
        if let b = o["fade_color"] as? Bool { s.fadeColor = b }
        if let b = o["prewarm"] as? Bool { s.prewarm = b }
        if let v = double(o["seed"]) { s.seed = Int(v.rounded()).clamped(to: 0...99) }
        return s
    }

    /// MOGA: lee el objeto `animation` de set_title_style; nil si pide quitarla.
    private static func textAnimArg(_ o: [String: Any], base: TextAnim?) throws -> TextAnim? {
        var a = base ?? TextAnim()
        if let n = o["preset"] as? String {
            if n.lowercased() == "none" { return nil }
            guard let k = TextAnim.Preset(rawValue: n.lowercased()) else {
                throw MCPToolError("Animation presets: none, \(TextAnim.Preset.allCases.map(\.rawValue).joined(separator: ", ")).")
            }
            a.preset = k
        }
        if let n = o["by"] as? String {
            guard let u = TextAnim.Unit(rawValue: n.lowercased()) else { throw MCPToolError("by is character, word or line.") }
            a.unit = u
        }
        if let v = double(o["duration"]) { a.duration = v.clamped(to: TextAnim.durationRange) }
        if let v = double(o["delay"]) { a.stagger = v.clamped(to: TextAnim.staggerRange) }
        if let v = double(o["distance"]) { a.distance = v.clamped(to: TextAnim.distanceRange) }
        if let b = o["out"] as? Bool { a.animateOut = b }
        return a
    }

    /// MOGA: lee el objeto `shape` de add_solid / set_effects sobre una forma de partida.
    private static func shapeArg(_ o: [String: Any], base: ShapeSpec) throws -> ShapeSpec {
        var s = base
        if let k = o["kind"] as? String {
            guard let kind = ShapeSpec.Kind(rawValue: k.lowercased()) else {
                throw MCPToolError("Shape kinds: \(ShapeSpec.Kind.allCases.map(\.rawValue).joined(separator: ", ")).")
            }
            s.kind = kind
        }
        if let v = double(o["width"]) { s.width = (v / 100).clamped(to: ShapeSpec.sizeRange) }
        if let v = double(o["height"]) { s.height = (v / 100).clamped(to: ShapeSpec.sizeRange) }
        if let v = double(o["corner"]) { s.corner = v.clamped(to: 0...100) }
        if let v = double(o["points"]) { s.points = Int(v.rounded()).clamped(to: 3...12) }
        if let v = double(o["inner"]) { s.inner = v.clamped(to: 10...90) }
        if let v = double(o["outline"]) { s.outline = v.clamped(to: 0...60) }
        if let c = try colorArg(o["outline_color"]) { s.outlineColor = c }
        return s
    }

    private static func colorArg(_ v: Any?) throws -> RGBA? {
        guard let s = (v as? String)?.trimmingCharacters(in: .whitespaces) else { return nil }
        let h = s.hasPrefix("#") ? String(s.dropFirst()) : s
        guard h.count == 6, let n = UInt32(h, radix: 16) else { throw MCPToolError("Colors are hex, like #FF4A1C.") }
        return RGBA(r: Double(n >> 16 & 255) / 255, g: Double(n >> 8 & 255) / 255, b: Double(n & 255) / 255, a: 1)
    }

    private static func double(_ v: Any?) -> Double? { (v as? Double) ?? (v as? Int).map(Double.init) }

    /// The tools above; nil for a name that isn't one of them.
    static func callMore(_ name: String, _ args: [String: Any], model: EditorModel, who: String, draft: MCPDraft?) async throws -> [[String: Any]]? {
        func now() -> Project { draft?.project ?? model.project }
        func text(_ s: String) -> [[String: Any]] { [["type": "text", "text": s]] }
        func json(_ v: Any) -> [[String: Any]] {
            let d = (try? JSONSerialization.data(withJSONObject: v, options: [.prettyPrinted, .sortedKeys])) ?? Data()
            return text(String(data: d, encoding: .utf8) ?? "{}")
        }
        let p = now()

        switch name {
        case "export":
            if draft != nil { throw MCPToolError("export isn't available while making a Magic edit; the person can export it when it's done.") }
            model.commitLive()
            let q = model.project
            guard !q.clips.isEmpty else { throw MCPToolError("The timeline is empty.") }
            var s = ExportSettings()
            if let fmt = (args["format"] as? String)?.lowercased() {
                switch fmt {
                case "video", "mp4": s.selectFormat(.mp4)
                case "mov", "quicktime": s.selectFormat(.mov)
                case "mkv", "matroska": s.selectFormat(.mkv)
                case "webm": s.selectFormat(.webm)
                case "gif": s.selectFormat(.gif)
                case "apng": s.selectFormat(.apng)
                case "png_sequence", "png": s.selectFormat(.pngSequence)
                case "exr_sequence", "exr": s.selectFormat(.exrSequence)
                case "audio", "wav": s.selectFormat(.wav)
                case "m4a": s.selectFormat(.m4a)
                case "mp3": s.selectFormat(.mp3)
                case "flac": s.selectFormat(.flac)
                case "fcpxml": s.selectFormat(.fcpxml)
                default: throw MCPToolError("format is mp4, mov, mkv, webm, gif, apng, png_sequence, exr_sequence, wav, m4a, mp3, flac or fcpxml.")
                }
            }
            if let shape = args["shape"] as? String {
                guard let v = ExportSettings.Shape(rawValue: shape) else { throw MCPToolError("shape is original, vertical, square or portrait.") }
                s.shape = v
            }
            if let h = args["height"] as? Int {
                guard (144...4320).contains(h) else { throw MCPToolError("height is 144…4320.") }
                s.height = h
            }
            if let c = (args["codec"] as? String)?.lowercased() {
                switch c {
                case "h264": s.codec = .h264
                case "hevc", "h265": s.codec = .hevc
                case "hevc_alpha": s.codec = .hevcAlpha; s.includeAlpha = true
                case "prores4444", "prores_4444": s.codec = .prores4444
                case "prores4444xq", "prores_4444_xq": s.codec = .prores4444XQ
                case "prores422hq", "prores_422_hq": s.codec = .prores422HQ
                case "prores422", "prores_422": s.codec = .prores422
                case "prores422lt", "prores_422_lt": s.codec = .prores422LT
                case "prores422proxy", "prores_422_proxy": s.codec = .prores422Proxy
                case "dnxhr_hqx", "dnxhrhqx": s.codec = .dnxhrHQX
                case "dnxhr_hq", "dnxhrhq", "dnxhr": s.codec = .dnxhrHQ
                case "dnxhr_sq", "dnxhrsq": s.codec = .dnxhrSQ
                case "qtrle", "animation": s.codec = .qtrle
                case "cineform", "cfhd": s.codec = .cineform
                case "utvideo": s.codec = .utvideo
                case "ffv1": s.codec = .ffv1
                case "vp9": s.codec = .vp9
                case "av1": s.codec = .av1
                default: throw MCPToolError("Unknown codec '\(c)'.")
                }
            }
            if let alpha = args["alpha"] as? Bool { s.includeAlpha = alpha }
            if args["alpha"] as? Bool == true, !s.exportsAlpha {
                throw MCPToolError("\(s.format.rawValue) with \(s.codec.rawValue) can't store an alpha channel; the transparent areas would come out black. Use mov with prores4444, prores4444xq, hevc_alpha, cineform, utvideo or ffv1; webm with vp9; gif; apng; png_sequence; or exr_sequence.")
            }
            if (args["quality"] as? String) == "web" { s.quality = .web }
            if let a = args["include_audio"] as? Bool { s.includeAudio = a }
            if let l = double(args["loudness"]) {
                guard (-40...(-5)).contains(l) else { throw MCPToolError("loudness is a LUFS target, -40…-5 (like -14).") }
                s.loudness = l
            }
            if args["range_only"] as? Bool == true {
                guard q.playRange != nil else { throw MCPToolError("There's no in/out range; set_in_out sets one.") }
                s.rangeOnly = true
            }
            s.reframe = CGPoint(x: (double(args["reframe_x"]) ?? 0.5).clamped(to: 0...1), y: (double(args["reframe_y"]) ?? 0.5).clamped(to: 0...1))
            if s.format.isAudioOnly, !q.clips.contains(where: { $0.kind == .audio }) { throw MCPToolError("There's no sound on the timeline.") }
            // Where the person last exported to, else beside the project, else Movies.
            let fm = FileManager.default
            var isDir: ObjCBool = false
            let folder: URL = {
                if let d = q.exportDir, fm.fileExists(atPath: d, isDirectory: &isDir), isDir.boolValue { return URL(fileURLWithPath: d) }
                if let f = model.fileURL?.deletingLastPathComponent() { return f }
                return fm.urls(for: .moviesDirectory, in: .userDomainMask)[0]
            }()
            var base = ((args["name"] as? String) ?? q.exportName ?? model.title).trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            if base.isEmpty { base = model.title }
            let extSuffix = s.format.isSequence ? "" : "." + s.fileExtension
            var url = folder.appendingPathComponent(base + extSuffix)
            var n = 2
            while fm.fileExists(atPath: url.path) || model.exports.items.contains(where: { $0.url == url }) {
                url = folder.appendingPathComponent("\(base) \(n)\(extSuffix)")
                n += 1
            }
            model.exports.add(project: q, media: model.media, settings: s, url: url)
            let size = s.renderSize(for: s.output(q))
            var out: [String: Any] = ["file": url.path, "size": s.format.isAudioOnly ? "audio" : "\(Int(size.width))×\(Int(size.height))",
                                      "status": "started", "alpha": s.exportsAlpha]
            if args["wait"] as? Bool == true {
                let started = Date()
                while Date().timeIntervalSince(started) < 240 {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    guard let item = model.exports.items.first(where: { $0.url == url }) else { break }
                    switch item.status {
                    case .done:
                        out["status"] = "done"
                        if let r = item.reached { out.merge(Self.loudnessJSON(r, target: item.settings.loudness)) { $1 } }
                        return json(out)
                    case .failed(let why): throw MCPToolError("The export failed: \(why)")
                    case .cancelled: out["status"] = "cancelled"; return json(out)
                    default: continue
                    }
                }
                out["status"] = "still exporting; export_status says when it's done"
            }
            return json(out)

        case "export_status":
            let items = model.exports.items.map { item -> [String: Any] in
                let status: String = switch item.status {
                case .waiting: "waiting"
                case .running: "running"
                case .done: "done"
                case .failed(let why): "failed: \(why)"
                case .cancelled: "cancelled"
                }
                var d: [String: Any] = ["file": item.url.path, "status": status]
                if let r = item.reached { d.merge(Self.loudnessJSON(r, target: item.settings.loudness)) { $1 } }
                if item.status == .running { d["progress"] = NSDecimalNumber(string: String(format: "%.2f", model.exports.progress)) }
                return d
            }
            if items.isEmpty { return json(["exports": [Any](), "note": "Nothing exporting, and nothing finished recently."] as [String: Any]) }
            return json(["exports": items] as [String: Any])

        case "search_media":
            let shows = (args["shows"] as? String)?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
            let said = (args["said"] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
            guard !shows.isEmpty || !said.isEmpty else { throw MCPToolError("Give shows and/or said.") }
            let words = shows.split(separator: " ").map(String.init).filter { !["a", "an", "the", "of", "in", "on", "at", "with"].contains($0) }
            var found: [[String: Any]] = []
            var unseen = 0, unheard = 0
            for a in p.assets {
                var hit: [String: Any] = ["asset_id": a.id.uuidString, "name": a.name]
                if !words.isEmpty {
                    let tags = model.media.sceneTags(a.id)
                    if tags == nil, a.kind != .audio { unseen += 1 }
                    guard words.allSatisfy({ w in a.name.lowercased().contains(w) || tags?.shows(w) == true }) else { continue }
                    let matched = words.flatMap { tags?.matching($0) ?? [] }
                    if !matched.isEmpty {
                        hit["shows"] = matched.map { ["tag": $0.name, "times": $0.times.prefix(8).map { round3($0) }] as [String: Any] }
                    }
                }
                if !said.isEmpty {
                    guard a.kind != .image else { continue }
                    guard let t = model.media.transcript(a.id) else { unheard += 1; continue }
                    let places = t.occurrences(said)
                    guard !places.isEmpty else { continue }
                    hit["said"] = places.prefix(10).map { ["start": round3($0.start), "end": round3($0.end), "words": $0.context] as [String: Any] }
                }
                found.append(hit)
            }
            var out: [String: Any] = ["found": found, "times": "Seconds in each file, like source_start."]
            var notes: [String] = []
            if unseen > 0 { notes.append("\(unseen) item\(unseen == 1 ? " hasn't" : "s haven't") been looked through yet") }
            if unheard > 0 { notes.append("\(unheard) haven't been heard yet (get_transcript hears one now)") }
            if !notes.isEmpty { out["note"] = notes.joined(separator: "; ") + "." }
            return json(out)

        case "set_marker":
            let tint = try (args["color"] as? String).map { c -> Marker.Tint in
                guard let t = Marker.Tint(rawValue: c) else { throw MCPToolError("color is " + Marker.Tint.allCases.map(\.rawValue).joined(separator: ", ") + ".") }
                return t
            }
            let time = double(args["time"]).map { p.snapFrame(max(0, $0)) }
            let label = args["name"] as? String
            var id = UUID()
            if let s = args["marker_id"] as? String {
                guard let m = p.markerList.first(where: { $0.id.uuidString == s.uppercased() }) else { throw MCPToolError("No marker \(s); get_project lists them.") }
                id = m.id
                try await perform([.change(nil, "Marker") { q in
                    guard let i = q.markers?.firstIndex(where: { $0.id == m.id }) else { return }
                    if let time { q.markers![i].time = time }
                    if let label { q.markers![i].name = label }
                    if let tint { q.markers![i].tint = tint }
                }], model, who, draft)
            } else {
                guard let time else { throw MCPToolError("time is needed for a new marker.") }
                let m = Marker(id: id, time: time, name: label ?? "Marker \((p.markers?.count ?? 0) + 1)", tint: tint ?? .yellow)
                try await perform([.change(nil, "Marker") { q in q.markers = (q.markers ?? []) + [m] }], model, who, draft)
            }
            guard let m = now().markerList.first(where: { $0.id == id }) else { throw MCPToolError("The marker didn't stick.") }
            return json(["id": m.id.uuidString, "time": round3(m.time), "name": m.name, "color": m.tint.rawValue])

        case "delete_markers":
            let ids: Set<UUID> = args["all"] as? Bool == true ? Set(p.markerList.map(\.id))
                : Set(((args["marker_ids"] as? [String]) ?? []).compactMap { UUID(uuidString: $0) })
            guard !ids.isEmpty else { throw MCPToolError("Give marker_ids, or all: true.") }
            try await perform([.change(nil, "Markers") { q in
                q.markers?.removeAll { ids.contains($0.id) }
                if q.markers?.isEmpty == true { q.markers = nil }
            }], model, who, draft)
            return text("\(now().markerList.count) marker\(now().markerList.count == 1 ? "" : "s") left.")

        case "set_in_out":
            if args["clear"] as? Bool == true {
                try await perform([.change(nil, "Clear in/out") { q in q.inPoint = nil; q.outPoint = nil }], model, who, draft)
                return text("No in/out range.")
            }
            let i = double(args["in"]).map { p.snapFrame(max(0, $0)) }
            let o = double(args["out"]).map { p.snapFrame(max(0, $0)) }
            guard i != nil || o != nil else { throw MCPToolError("Give in and/or out, or clear: true.") }
            if let i, let o, o <= i { throw MCPToolError("out has to be after in.") }
            try await perform([.change(nil, "In/out") { q in
                if let i { q.inPoint = i; if let out = q.outPoint, out <= i { q.outPoint = nil } }
                if let o { q.outPoint = o; if let inn = q.inPoint, inn >= o { q.inPoint = nil } }
            }], model, who, draft)
            let r = now().playRange
            return json(["in": r.map { round3($0.start) } ?? NSNull(), "out": r.map { round3($0.end) } ?? NSNull()])

        case "set_effects":
            let c = try clipArg(args, p)
            func removes(_ v: Any?) -> Bool { v as? Bool == false || (v as? [String: Any])?["remove"] as? Bool == true }
            // Voice Isolation goes on the sound: this clip if it's sound, else the sound linked to it.
            var enhanceEdits: [MagicEdit] = []
            if args["voice_isolation"] != nil {
                let sounds = c.kind == .audio ? [c] : p.clips.filter { $0.kind == .audio && $0.linkID != nil && $0.linkID == c.linkID }
                guard !sounds.isEmpty else { throw MCPToolError("\(p.name(of: c)) has no sound to enhance.") }
                for snd in sounds {
                    var e: VoiceIsolation? = snd.voiceIsolation
                    if removes(args["voice_isolation"]) { e = nil } else if let o = args["voice_isolation"] as? [String: Any] {
                        var v = e ?? VoiceIsolation()
                        v.on = o["on"] as? Bool ?? true
                        if let x = double(o["amount"]) { v.amount = x.clamped(to: 0...100) }
                        e = v
                    }
                    let value = e
                    enhanceEdits.append(.change(snd.id, "Voice Isolation") { q in if let i = q.index(of: snd.id) { q.clips[i].voiceIsolation = value } })
                }
            }
            if c.kind == .audio {
                guard !enhanceEdits.isEmpty else { throw MCPToolError("Sound takes voice_isolation; the other effects are for pictures.") }
                try await perform(enhanceEdits, model, who, draft)
                return json(clipsJSON([c.id], now()))
            }
            guard c.isTransformable else { throw MCPToolError(c.kind == .text ? "Titles have their own outline and shadow: set_title_style." : "Sound has no picture.") }
            var mask = c.mask, key = c.greenScreen, shadow = c.dropShadow
            if removes(args["mask"]) { mask = nil } else if let o = args["mask"] as? [String: Any] {
                var m = mask ?? ClipMask()
                m.on = o["on"] as? Bool ?? true
                if let v = double(o["x"]) { m.x = v.clamped(to: -1...2) }
                if let v = double(o["y"]) { m.y = v.clamped(to: -1...2) }
                if let v = double(o["width"]) { m.width = v.clamped(to: 0.02...2) }
                if let v = double(o["height"]) { m.height = v.clamped(to: 0.02...2) }
                if let v = double(o["feather"]) { m.feather = v.clamped(to: 0...200) }
                if let v = double(o["corners"]) { m.corners = v.clamped(to: 0...100) }
                if let v = double(o["shadow"]) { m.shadow = v.clamped(to: 0...100) }
                mask = m
            }
            // MOGA: máscaras vectoriales (caminos de Bézier). Una entrada sin index añade una; con index cambia esa.
            var masks = c.vectorMasks ?? []
            if let list = args["vector_masks"] as? [Any] {
                for raw in list {
                    guard let o = raw as? [String: Any] else { throw MCPToolError("Each vector mask must be an object.") }
                    let index = o["index"].flatMap { double($0) }.map { Int($0.rounded()) }
                    if removes(o) {
                        guard let i = index, i >= 0, i < masks.count else {
                            throw MCPToolError("A vector mask to remove needs an index (0...\(masks.count - 1)).")
                        }
                        masks.remove(at: i)
                        continue
                    }
                    var m = index.flatMap { $0 >= 0 && $0 < masks.count ? masks[$0] : nil } ?? VectorMask()
                    if let s = o["shape"] as? String {
                        guard let kind = VectorMask.Shape(rawValue: s.lowercased()) else {
                            throw MCPToolError("Vector mask shapes: \(VectorMask.Shape.allCases.map(\.rawValue).joined(separator: ", ")).")
                        }
                        m.shape = kind
                    }
                    if let s = o["mode"] as? String {
                        guard let mode = VectorMask.Mode(rawValue: s.lowercased()) else {
                            throw MCPToolError("Vector mask modes: \(VectorMask.Mode.allCases.map(\.rawValue).joined(separator: ", ")).")
                        }
                        m.mode = mode
                    }
                    if let v = double(o["x"]) { m.x = v.clamped(to: -1...2) }
                    if let v = double(o["y"]) { m.y = v.clamped(to: -1...2) }
                    if let v = double(o["width"]) { m.width = v.clamped(to: 0.01...4) }
                    if let v = double(o["height"]) { m.height = v.clamped(to: 0.01...4) }
                    if let v = double(o["corner"]) { m.corner = (v / 100).clamped(to: 0...1) }
                    if let v = double(o["points"]) { m.points = Int(v.rounded()).clamped(to: 3...12) }
                    if let v = double(o["inner"]) { m.inner = (v / 100).clamped(to: 0...1) }
                    if let v = double(o["feather"]) { m.feather = v.clamped(to: 0...200) }
                    if let v = double(o["expansion"]) { m.expansion = v.clamped(to: -100...100) }
                    if let v = double(o["opacity"]) { m.opacity = (v / 100).clamped(to: 0...1) }
                    if let v = o["inverted"] as? Bool { m.inverted = v }
                    if let v = double(o["offset_x"]) { m.offsetX = v.clamped(to: -2...2) }
                    if let v = double(o["offset_y"]) { m.offsetY = v.clamped(to: -2...2) }
                    if let b = o["follows_track"] as? Bool { m.followsTrack = b }
                    if let v = double(o["stroke_width"]) { m.strokeWidth = v.clamped(to: 0...200) }
                    if o["stroke_color"] is NSNull {
                        m.strokeColor = nil
                    } else if let hexStr = o["stroke_color"] as? String {
                        if hexStr.isEmpty || hexStr.lowercased() == "none" { m.strokeColor = nil }
                        else { m.strokeColor = try colorArg(hexStr) }
                    }
                    if let v = double(o["stroke_opacity"]) { m.strokeOpacity = (v / 100).clamped(to: 0...1) }
                    if let b = o["fill_enabled"] as? Bool { m.fillEnabled = b }
                    if let s = o["stroke_cap"] as? String {
                        let low = s.lowercased()
                        m.strokeCap = (low == "butt" || low == "flat") ? "butt" : (low == "square" ? "square" : "round")
                    }
                    if let s = o["stroke_join"] as? String {
                        let low = s.lowercased()
                        m.strokeJoin = low == "miter" ? "miter" : (low == "bevel" ? "bevel" : "round")
                    }
                    if let v = double(o["miter_limit"]) { m.miterLimit = v.clamped(to: 1...20) }
                    if let v = double(o["dash_length"]) { m.dashLength = v.clamped(to: 0...200) }
                    if let v = double(o["dash_gap"]) { m.dashGap = v.clamped(to: 0...200) }
                    if let v = double(o["dash_offset"]) { m.dashOffset = v }
                    if let v = double(o["trim_start"]) { m.trimStart = v.clamped(to: 0...100) }
                    if let v = double(o["trim_end"]) { m.trimEnd = v.clamped(to: 0...100) }
                    if let v = double(o["trim_offset"]) { m.trimOffset = v }
                    if let v = double(o["taper_start_length"]) { m.taperStartLength = v.clamped(to: 0...100) }
                    if let v = double(o["taper_end_length"]) { m.taperEndLength = v.clamped(to: 0...100) }
                    if let v = double(o["taper_start_width"]) { m.taperStartWidth = v.clamped(to: 0...100) }
                    if let v = double(o["taper_end_width"]) { m.taperEndWidth = v.clamped(to: 0...100) }
                    if let v = double(o["wave_amount"]) { m.waveAmount = v.clamped(to: 0...100) }
                    if let v = double(o["wave_length"]) { m.waveLength = v.clamped(to: 4...300) }
                    if let v = double(o["wave_phase"]) { m.wavePhase = v }
                    if let v = double(o["brush_hardness"]) { m.brushHardness = v.clamped(to: 0...100) }
                    if let s = o["paint_style"] as? String {
                        let low = s.lowercased()
                        m.paintStyle = (low == "onoriginal" || low == "over") ? "onOriginal"
                            : ((low == "ontransparent" || low == "only") ? "onTransparent" : "reveal")
                    }
                    // MOGA: trazado libre con vértices Bézier (Pen Tool por MCP: líneas abiertas o figuras cerradas).
                    if let verts = o["vertices"] as? [[String: Any]], !verts.isEmpty {
                        var parsed: [VectorMaskVertex] = []
                        for vd in verts {
                            guard let vx = double(vd["x"]), let vy = double(vd["y"]) else { continue }
                            parsed.append(VectorMaskVertex(
                                x: vx, y: vy,
                                inX: double(vd["in_x"]) ?? 0, inY: double(vd["in_y"]) ?? 0,
                                outX: double(vd["out_x"]) ?? 0, outY: double(vd["out_y"]) ?? 0
                            ))
                        }
                        m.shape = .freeform
                        m.path = VectorMaskPath(vertices: parsed, closed: (o["closed"] as? Bool) ?? true)
                        m.syncBounds()
                    } else if m.shape == .freeform, !m.path.vertices.isEmpty {
                        if let b = o["closed"] as? Bool { m.path.closed = b }
                    } else {
                        // El camino se rehace desde la forma y sus medidas.
                        m.regenerate()
                        if let b = o["closed"] as? Bool { m.path.closed = b }
                    }
                    if let i = index, i >= 0, i < masks.count { masks[i] = m } else { masks.append(m) }
                }
            }
            let masksValue = masks.isEmpty ? nil : masks
            if removes(args["green_screen"]) { key = nil } else if let o = args["green_screen"] as? [String: Any] {
                guard c.kind != .solid else { throw MCPToolError("A solid has no screen to take out.") }
                var k = key ?? ChromaKey()
                k.on = o["on"] as? Bool ?? true
                if let s = o["screen"] as? String { k.blue = s == "blue" }
                if let v = double(o["threshold"]) { k.threshold = v.clamped(to: 0...100) }
                if let v = double(o["feather"]) { k.feather = v.clamped(to: 0...100) }
                key = k
            }
            var stylize = c.stylize
            if removes(args["stylize"]) { stylize = nil } else if let o = args["stylize"] as? [String: Any] {
                var v = stylize ?? Stylize()
                v.on = o["on"] as? Bool ?? true
                if let x = double(o["vignette"]) { v.vignette = x.clamped(to: 0...100) }
                if let x = double(o["grain"]) { v.grain = x.clamped(to: 0...100) }
                if let x = double(o["chroma"]) { v.aberration = x.clamped(to: 0...100) }
                if let x = double(o["pixelate"]) { v.pixelate = x.clamped(to: 0...100) }
                if let x = double(o["glitch"]) { v.glitch = x.clamped(to: 0...100) }
                if let m = (o["mirror"] as? String).flatMap({ Stylize.Mirror(rawValue: $0.lowercased()) }) { v.mirror = m }
                stylize = v
            }
            // MOGA: la sombra que el Inspector llama "Drop Shadow" (el Adjust del panel), con sus medidas.
            var dropShadow = shadow
            if removes(args["drop_shadow"]) { dropShadow = nil } else if let o = args["drop_shadow"] as? [String: Any] {
                var s = dropShadow ?? TextShadow()
                s.on = o["on"] as? Bool ?? true
                if let c = try colorArg(o["color"]) { s.color = c }
                if let v = double(o["opacity"]) { s.opacity = v.clamped(to: 0...1) }
                if let v = double(o["blur"]) { s.blur = v.clamped(to: 0...120) }
                if let v = double(o["distance"]) { s.distance = v.clamped(to: 0...120) }
                dropShadow = s
            }
            var fxList = c.fx
            if let o = args["fx"] as? [String: Any] {
                var list = fxList ?? []
                // El orden de las claves de un diccionario no está garantizado: se ordena para que la misma llamada
                // aplique siempre los efectos en el mismo orden (y se dibujen igual).
                for kind in o.keys.sorted() {
                    let raw = o[kind]
                    guard let def = FXLibrary.def(kind) else {
                        throw MCPToolError("There's no effect '\(kind)'. Kinds: \(FXLibrary.all.map(\.kind).joined(separator: ", ")).")
                    }
                    if removes(raw) { list.removeAll { $0.kind == kind }; continue }
                    let vals = raw as? [String: Any] ?? [:]
                    var inst = list.first { $0.kind == kind } ?? FXLibrary.newInstance(kind) ?? FXInstance(kind: kind)
                    inst.on = vals["on"] as? Bool ?? true
                    for p in def.params + [FXLibrary.amountParam] {
                        if let x = double(vals[p.key]) { inst.values[p.key] = x.clamped(to: p.range) }
                    }
                    if let i = list.firstIndex(where: { $0.kind == kind }) { list[i] = inst } else { list.append(inst) }
                }
                fxList = list.isEmpty ? nil : list
            }
            var shapeValue = c.shape
            if c.kind == .solid {
                if removes(args["shape"]) { shapeValue = nil }
                else if let o = args["shape"] as? [String: Any] { shapeValue = try shapeArg(o, base: c.shape ?? ShapeSpec()) }
            } else if args["shape"] != nil { throw MCPToolError("Only a solid takes a shape: add one with add_solid.") }
            var particlesValue = c.particles
            if c.kind == .solid {
                if removes(args["particles"]) { particlesValue = nil }
                else if let o = args["particles"] as? [String: Any] { particlesValue = try particlesArg(o, base: c.particles ?? ParticleSpec()) }
            } else if args["particles"] != nil { throw MCPToolError("Only a solid takes particles: add one with add_solid.") }
            var blendValue = c.blend
            if let b = args["blend"] as? String {
                let key = b.lowercased().replacingOccurrences(of: " ", with: "")
                guard let m = BlendMode.allCases.first(where: { $0.rawValue.lowercased() == key || $0.label.lowercased().replacingOccurrences(of: " ", with: "") == key }) else {
                    throw MCPToolError("There's no blend mode '\(b)'. Modes: \(BlendMode.allCases.map(\.rawValue).joined(separator: ", ")).")
                }
                blendValue = m == .normal ? nil : m
            }
            var animEdits: [(inout Clip) -> Void] = []
            if let list = args["keyframes"] as? [[String: Any]] {
                for o in list {
                    guard let prop = o["property"] as? String else { throw MCPToolError("Each keyframe needs a property.") }
                    var key = prop
                    var range: ClosedRange<Double>
                    var k = 1.0
                    if let ap = AnimProp(rawValue: prop) {
                        range = ap.range
                        k = ap.shown.k
                    } else if prop.hasPrefix("fx:") {
                        let parts = prop.dropFirst(3).split(separator: ".", maxSplits: 1).map(String.init)
                        guard parts.count == 2, let def = FXLibrary.def(parts[0]),
                              let param = (def.params + [FXLibrary.amountParam]).first(where: { $0.key == parts[1] }) else {
                            throw MCPToolError("There's no effect control '\(prop)'. Use fx:<kind>.<control>, e.g. fx:glow.intensity.")
                        }
                        guard let inst = (fxList ?? []).first(where: { $0.kind == parts[0] }) else {
                            throw MCPToolError("Add the effect '\(parts[0])' first (the fx argument) before animating it.")
                        }
                        key = ClipAnim.fxKey(inst.id, param.key)
                        range = param.range
                    } else {
                        throw MCPToolError("Can't animate '\(prop)'. Use x, y, scale, rotation, opacity or fx:<kind>.<control>.")
                    }
                    let (lo, hi, kk, kind) = (range.lowerBound, range.upperBound, k, key)
                    if o["clear"] as? Bool == true { animEdits.append { $0.clearTrack(kind) }; continue }
                    guard let time = double(o["time"]) else { throw MCPToolError("A keyframe needs a time (seconds on the timeline).") }
                    guard time >= c.start - 1e-6, time <= c.end + 1e-6 else {
                        throw MCPToolError("Keyframe time \(round3(time)) is outside the clip (\(round3(c.start))...\(round3(c.end))).")
                    }
                    if o["remove"] as? Bool == true { animEdits.append { $0.removeKey(kind, at: time) }; continue }
                    guard let raw = double(o["value"]) else { throw MCPToolError("A keyframe needs a value.") }
                    let value = (raw / kk).clamped(to: lo...hi)
                    let ease = (o["ease"] as? String).flatMap { KeyEase(rawValue: $0) }
                    if o["ease"] != nil, ease == nil { throw MCPToolError("ease is one of: \(KeyEase.allCases.map(\.rawValue).joined(separator: ", ")).") }
                    animEdits.append { $0.setKey(kind, value, at: time, ease: ease) }
                }
            }
            var hueSat = c.hueSaturation, levels = c.levels
            let footage = c.kind == .video || c.kind == .image
            if removes(args["hue_saturation"]) { hueSat = nil } else if let o = args["hue_saturation"] as? [String: Any] {
                guard footage else { throw MCPToolError("Hue/Saturation is for video and photos.") }
                var v = hueSat ?? HueSaturation()
                v.on = o["on"] as? Bool ?? true
                let range = (o["range"] as? String).flatMap { HueSaturation.Range(rawValue: $0.lowercased()) } ?? .master
                var sh = v.shift(range)
                if let x = double(o["hue"]) { sh.hue = x.clamped(to: -180...180) }
                if let x = double(o["saturation"]) { sh.saturation = x.clamped(to: -100...100) }
                if let x = double(o["lightness"]) { sh.lightness = x.clamped(to: -100...100) }
                v.shifts[range] = sh.isZero ? nil : sh
                hueSat = v
            }
            if removes(args["levels"]) { levels = nil } else if let o = args["levels"] as? [String: Any] {
                guard footage else { throw MCPToolError("Levels is for video and photos.") }
                var v = levels ?? LevelsAdjust()
                v.on = o["on"] as? Bool ?? true
                if let x = double(o["black"]) { v.black = x.clamped(to: 0...254) }
                if let x = double(o["white"]) { v.white = x.clamped(to: 1...255) }
                if let x = double(o["midtones"]) { v.midtones = v.midtones(at: x) }
                if v.white <= v.black { v.white = min(255, v.black + 1) }
                levels = v
            }
            let (m, k, _, ds, hs, lv, sty, fxs) = (mask, key, shadow, dropShadow, hueSat, levels, stylize, fxList)
            try await perform([.change(c.id, "Effects") { q in
                guard let i = q.index(of: c.id) else { return }
                q.clips[i].mask = m
                q.clips[i].vectorMasks = masksValue
                q.clips[i].greenScreen = k
                q.clips[i].dropShadow = ds
                q.clips[i].hueSaturation = hs
                q.clips[i].levels = lv
                q.clips[i].stylize = sty
                q.clips[i].fx = fxs
                q.clips[i].blend = blendValue
                q.clips[i].shape = shapeValue
                q.clips[i].particles = particlesValue
                for edit in animEdits { edit(&q.clips[i]) }
            }] + enhanceEdits, model, who, draft)
            return json(clipsJSON([c.id], now()))

        case "set_transform":
            let c = try clipArg(args, p)
            let has3DArgs = args["is_3d"] != nil || args["pos_z"] != nil || args["rot_x"] != nil || args["rot_y"] != nil ||
                args["anchor_z"] != nil || args["extrusion_depth"] != nil || args["casts_shadows"] != nil ||
                args["accepts_lights"] != nil || args["mat_ambient"] != nil || args["mat_diffuse"] != nil ||
                args["mat_specular"] != nil || args["mat_shininess"] != nil || args["mat_metal"] != nil || args["mat_rough"] != nil
            let wantsBlur = args["motion_blur"] as? Bool
            // Un título sólo admite aquí el 3D y el desenfoque de movimiento.
            guard c.isTransformable || (c.kind == .text && (has3DArgs || wantsBlur != nil)) else {
                throw MCPToolError(c.kind == .text ? "Titles are placed with set_title_style (or pass 3D/material arguments)." : "Sound has no picture to move.")
            }
            var tf = args["reset"] as? Bool == true ? ClipTransform() : (c.transform ?? ClipTransform())
            if let s = double(args["scale"]) { tf.scale = s.clamped(to: ClipTransform.scaleRange) }
            if let x = double(args["x"]) { tf.x = x.clamped(to: -5...5) }
            if let y = double(args["y"]) { tf.y = y.clamped(to: -5...5) }
            if let v = double(args["anchor_x"]) { tf.anchorX = v == 0 ? nil : v.clamped(to: -2...2) }
            if let v = double(args["anchor_y"]) { tf.anchorY = v == 0 ? nil : v.clamped(to: -2...2) }
            // Zoom: from the full frame to this framing over the clip (as the Scale field's zoom button).
            if let z = args["zoom"] as? String {
                switch z {
                case "off":
                    tf.zoom = nil
                case "in", "in_out", "out":
                    let mode: ZoomMove.Mode = z == "in" ? .zoomIn : z == "out" ? .zoomOut : .inOut
                    let length = c.duration
                    if double(args["scale"]) == nil, tf.scale <= 1.01 { tf.scale = 2 }
                    var move = ZoomMove.starter(mode, length: length)
                    let m = double(args["zoom_seconds"]).map { min(max($0, 0.05), mode == .inOut ? length / 2 : length) }
                        ?? (move.p2 - move.p1 > 0 ? move.p2 - move.p1 : move.p4 - move.p3)
                    let start = double(args["zoom_start"])
                    switch mode {
                    case .zoomIn:
                        move.p1 = start ?? 0; move.p2 = move.p1 + m; move.p3 = length; move.p4 = length
                    case .zoomOut:
                        move.p1 = 0; move.p2 = 0; move.p3 = start ?? (length - m); move.p4 = move.p3 + m
                    case .inOut:
                        move.p1 = start ?? 0; move.p2 = move.p1 + m; move.p3 = max(move.p2, length - m); move.p4 = length
                    }
                    if let smooth = args["zoom_smooth"] as? Bool { move.smooth = smooth }
                    if let from = double(args["zoom_from"]) {
                        let clamped = from.clamped(to: ClipTransform.scaleRange)
                        move.from = abs(clamped - 1) < 1e-4 ? nil : clamped
                    }
                    move.fit(length: length)
                    tf.zoom = move
                default:
                    throw MCPToolError("zoom is in, in_out, out or off.")
                }
            } else {
                if let smooth = args["zoom_smooth"] as? Bool { tf.zoom?.smooth = smooth }
                if let from = double(args["zoom_from"]) {
                    let clamped = from.clamped(to: ClipTransform.scaleRange)
                    tf.zoom?.from = abs(clamped - 1) < 1e-4 ? nil : clamped
                }
            }
            // A point to frame: the picture is moved so that point is centred (kept within its edges when it fills).
            if let fx = double(args["focus_x"]) { tf.x = (-(fx.clamped(to: 0...1) - 0.5) * tf.scale).clamped(to: -5...5) }
            if let fy = double(args["focus_y"]) { tf.y = (-(fy.clamped(to: 0...1) - 0.5) * tf.scale).clamped(to: -5...5) }

            // Animated X and Y position moves (pan / tilt / dolly).
            func parseAxisMove(prefix: String, focusKey: String, existing: AxisMove?) throws -> AxisMove? {
                let explicitMode = args["\(prefix)_move"] as? String
                let fromRaw = double(args["\(prefix)_from"])
                let fromFocus = double(args[focusKey]).map { (-(($0.clamped(to: 0...1)) - 0.5) * tf.scale).clamped(to: -5...5) }
                let fromVal = (fromFocus ?? fromRaw)?.clamped(to: -5...5)
                let smoothArg = args["\(prefix)_smooth"] as? Bool
                let secArg = double(args["\(prefix)_seconds"])
                let startArg = double(args["\(prefix)_start"])
                let modeStr = explicitMode ?? (fromVal != nil && existing == nil ? "in" : nil)
                if let mStr = modeStr {
                    switch mStr {
                    case "off":
                        return nil
                    case "in", "in_out", "out":
                        let mode: ZoomMove.Mode = mStr == "in" ? .zoomIn : mStr == "out" ? .zoomOut : .inOut
                        let length = c.duration
                        let from = fromVal ?? existing?.from ?? 0
                        var move = AxisMove.starter(mode, from: from, length: length)
                        // Full-clip pan by default when starting from explicit `from` in `in` mode without `*_seconds`.
                        let defaultSpan = (explicitMode == nil && mode == .zoomIn) ? length : (move.p2 - move.p1 > 0 ? move.p2 - move.p1 : move.p4 - move.p3)
                        let span = secArg.map { min(max($0, 0.05), mode == .inOut ? length / 2 : length) } ?? defaultSpan
                        switch mode {
                        case .zoomIn:
                            move.p1 = startArg ?? 0; move.p2 = move.p1 + span; move.p3 = length; move.p4 = length
                        case .zoomOut:
                            move.p1 = 0; move.p2 = 0; move.p3 = startArg ?? (length - span); move.p4 = move.p3 + span
                        case .inOut:
                            move.p1 = startArg ?? 0; move.p2 = move.p1 + span; move.p3 = max(move.p2, length - span); move.p4 = length
                        }
                        move.smooth = smoothArg ?? existing?.smooth ?? true
                        move.fit(length: length)
                        return move
                    default:
                        throw MCPToolError("\(prefix)_move is in, in_out, out or off.")
                    }
                }
                guard var cur = existing else { return nil }
                if let fromVal { cur.from = fromVal }
                if let smoothArg { cur.smooth = smoothArg }
                if secArg != nil || startArg != nil {
                    let length = c.duration
                    let span = secArg.map { min(max($0, 0.05), cur.mode == .inOut ? length / 2 : length) }
                        ?? (cur.mode == .zoomOut ? cur.p4 - cur.p3 : cur.p2 - cur.p1)
                    switch cur.mode {
                    case .zoomIn:
                        cur.p1 = startArg ?? cur.p1; cur.p2 = cur.p1 + span; cur.p3 = length; cur.p4 = length
                    case .zoomOut:
                        cur.p1 = 0; cur.p2 = 0; cur.p3 = startArg ?? (length - span); cur.p4 = cur.p3 + span
                    case .inOut:
                        cur.p1 = startArg ?? cur.p1; cur.p2 = cur.p1 + span; cur.p3 = max(cur.p2, length - span); cur.p4 = length
                    }
                    cur.fit(length: length)
                }
                return cur
            }
            tf.xMove = try parseAxisMove(prefix: "x", focusKey: "from_focus_x", existing: tf.xMove)
            tf.yMove = try parseAxisMove(prefix: "y", focusKey: "from_focus_y", existing: tf.yMove)
            tf.clampOffsets()
            let set = tf
            // MOGA: el 3D de la capa (su interruptor, su profundidad y sus giros). Con la cámara de la
            // composición encendida, la capa se dibuja en perspectiva.
            // MOGA: el modo de fusion (lo anuncia el esquema de esta herramienta).
            var blendValue = c.blend
            if let b = args["blend"] as? String {
                let key = b.lowercased().replacingOccurrences(of: " ", with: "")
                guard let m = BlendMode.allCases.first(where: { $0.rawValue.lowercased() == key || $0.label.lowercased().replacingOccurrences(of: " ", with: "") == key }) else {
                    throw MCPToolError("There's no blend mode '\(b)'. Modes: \(BlendMode.allCases.map(\.rawValue).joined(separator: ", ")).")
                }
                blendValue = m == .normal ? nil : m
            }
            let laFusion = blendValue
            var set3D = c.layer3D ?? Layer3D()
            var cambia3D = false
            if let b = args["is_3d"] as? Bool { set3D.is3D = b; cambia3D = true }
            if let v = double(args["pos_z"]) { set3D.posZ = v.clamped(to: -100000...100000); cambia3D = true }
            if let v = double(args["rot_x"]) { set3D.rotX = v.clamped(to: -180...180); cambia3D = true }
            if let v = double(args["rot_y"]) { set3D.rotY = v.clamped(to: -180...180); cambia3D = true }
            if let v = double(args["anchor_z"]) { set3D.anchorZ = v.clamped(to: -100000...100000); cambia3D = true }
            if let v = double(args["extrusion_depth"]) { set3D.extrusionDepth = v.clamped(to: 0...160); set3D.is3D = true; cambia3D = true }
            if let b = args["casts_shadows"] as? Bool { set3D.castsShadows = b; cambia3D = true }
            if let b = args["accepts_lights"] as? Bool { set3D.acceptsLights = b; cambia3D = true }
            if let v = double(args["mat_ambient"]) { set3D.matAmbient = v.clamped(to: 0...2); cambia3D = true }
            if let v = double(args["mat_diffuse"]) { set3D.matDiffuse = v.clamped(to: 0...2); cambia3D = true }
            if let v = double(args["mat_specular"]) { set3D.matSpecular = v.clamped(to: 0...2); cambia3D = true }
            if let v = double(args["mat_shininess"]) { set3D.matShininess = v.clamped(to: 0.05...3); cambia3D = true }
            if let v = double(args["mat_metal"]) { set3D.matMetal = v.clamped(to: 0...1); cambia3D = true }
            if let v = double(args["mat_rough"]) { set3D.matRough = v.clamped(to: 0.02...1); cambia3D = true }
            let tres = set3D
            var edits: [MagicEdit] = []
            if let wantsBlur, wantsBlur != (c.motionBlur == true) {
                edits.append(.change(c.id, "Motion blur") { q in q.setMotionBlur(wantsBlur, clips: [c.id]) })
            }
            if c.isTransformable {
                edits.append(.change(c.id, "Transform") { q in if let i = q.index(of: c.id) { q.clips[i].transform = set.isIdentity ? nil : set } })
            }
            if cambia3D {
                edits.append(.change(c.id, "3D") { q in
                    if let i = q.index(of: c.id) { q.clips[i].layer3D = tres.isNeutral ? nil : tres }
                })
            }
            if laFusion != c.blend {
                edits.append(.change(c.id, "Blend") { q in
                    if let i = q.index(of: c.id) { q.clips[i].blend = laFusion }
                })
            }
            try await perform(edits, model, who, draft)
            return json(clipsJSON([c.id], now()))

        case "set_camera":
            let targetClip: Clip? = if let cid = args["clip_id"] as? String, !cid.isEmpty {
                try clipArg(args, p)
            } else { nil }
            if let tc = targetClip, tc.kind != .camera {
                throw MCPToolError("clip_id \(tc.id.uuidString) is not a 3D camera layer.")
            }
            var cam = targetClip?.camera3D ?? p.camera3D ?? Camera3DData()
            if let b = args["enabled"] as? Bool { cam.enabled = b }
            if let b = args["two_node"] as? Bool { cam.twoNode = b }
            if let b = args["auto_focus_poi"] as? Bool { cam.autoFocusPOI = b }
            if let mm = double(args["lens_mm"]) {
                cam.fov = Camera3DData.fovY(forFocalLength: mm.clamped(to: 8...300), compWidth: Double(p.width), compHeight: Double(p.height))
            }
            if let pid = args["parent_id"] as? String {
                cam.parentID = pid.isEmpty ? nil : UUID(uuidString: pid)
            }
            if let v = double(args["pos_x"]) { cam.posX = v.clamped(to: -100000...100000) }
            if let v = double(args["pos_y"]) { cam.posY = v.clamped(to: -100000...100000) }
            if let v = double(args["pos_z"]) { cam.posZ = v.clamped(to: -100000...100000) }
            if let v = double(args["poi_x"]) { cam.poiX = v.clamped(to: -100000...100000) }
            if let v = double(args["poi_y"]) { cam.poiY = v.clamped(to: -100000...100000) }
            if let v = double(args["poi_z"]) { cam.poiZ = v.clamped(to: -100000...100000) }
            if let v = double(args["rot_x"]) { cam.rotX = v.clamped(to: -180...180) }
            if let v = double(args["rot_y"]) { cam.rotY = v.clamped(to: -180...180) }
            if let v = double(args["rot_z"]) { cam.rotZ = v.clamped(to: -180...180) }
            if let v = double(args["fov"]) { cam.fov = v.clamped(to: 5...160) }
            if let b = args["dof"] as? Bool { cam.dofEnabled = b }
            if let v = double(args["dof_focus"]) { cam.dofFocus = v.clamped(to: 1...100000) }
            if let v = double(args["dof_aperture"]) { cam.dofAperture = v.clamped(to: 0...2000) }
            if let v = double(args["dof_blur"]) { cam.dofBlur = v.clamped(to: 0...1000) }
            if let v = double(args["bloom"]) { cam.bloom = v.clamped(to: 0...100) }
            if let v = double(args["bloom_threshold"]) { cam.bloomThreshold = v.clamped(to: 0...100) }
            if let v = double(args["ambient_occlusion"]) { cam.ambientOcclusion = v.clamped(to: 0...100) }
            if let v = args["iris_sides"] as? Int { cam.irisSides = min(max(v, 0), 10) }
            if let v = double(args["iris_rotation"]) { cam.irisRotation = v.clamped(to: -180...180) }
            let laCamara = cam
            if let tc = targetClip {
                try await perform([.change(tc.id, "Camera Layer") { q in
                    if let i = q.index(of: tc.id) { q.clips[i].camera3D = laCamara }
                }], model, who, draft)
            } else {
                try await perform([.change(nil, "Camera") { q in q.camera3D = laCamara }], model, who, draft)
            }
            return json(["camera": ["clip_id": targetClip == nil ? NSNull() as Any : targetClip!.id.uuidString as Any,
                                    "enabled": laCamara.enabled, "two_node": laCamara.effectiveTwoNode,
                                    "auto_focus_poi": laCamara.effectiveAutoFocusPOI,
                                    "pos": [laCamara.posX, laCamara.posY, laCamara.posZ],
                                    "poi": [laCamara.poiX, laCamara.poiY, laCamara.poiZ],
                                    "rotation": [laCamara.rotX, laCamara.rotY, laCamara.rotZ],
                                    "fov": laCamara.fov, "dof": laCamara.dofEnabled,
                                    "dof_focus": laCamara.dofFocus, "dof_aperture": laCamara.dofAperture, "dof_blur": laCamara.dofBlur,
                                    "bloom": laCamara.bloom, "bloom_threshold": laCamara.bloomThreshold, "ambient_occlusion": laCamara.ambientOcclusion]])

        case "add_camera_layer":
            let mm = double(args["lens_mm"]) ?? 50
            let preset: Camera3DData.LensPreset = switch mm {
            case ..<20: .mm15
            case ..<30: .mm24
            case ..<42: .mm35
            case ..<65: .mm50
            case ..<105: .mm80
            default: .mm135
            }
            let id = model.addCameraLayer(preset: preset)
            let start = double(args["start"])
            let dur = double(args["duration"])
            let twoNode = args["two_node"] as? Bool
            if start != nil || dur != nil || twoNode != nil || double(args["lens_mm"]) != nil {
                model.mutate { q in
                    if let i = q.index(of: id) {
                        if let start { q.clips[i].start = max(0, start) }
                        if let dur { q.clips[i].duration = max(0.1, dur) }
                        if let twoNode { q.clips[i].camera3D?.twoNode = twoNode }
                        if let exact = double(args["lens_mm"]) {
                            q.clips[i].camera3D?.fov = Camera3DData.fovY(forFocalLength: exact.clamped(to: 8...300), compWidth: Double(q.width), compHeight: Double(q.height))
                        }
                    }
                }
            }
            return json(clipsJSON([id], now()))

        case "add_light_layer":
            let kindStr = (args["light_type"] as? String)?.lowercased() ?? "point"
            let kind: Light3DData.LightKind = switch kindStr {
            case "spot": .spot
            case "directional", "parallel": .directional
            case "ambient": .ambient
            default: .point
            }
            let id = model.addLightLayer(kind: kind)
            let col = try colorArg(args["color"])
            let intensity = double(args["intensity"])
            let shadows = args["casts_shadows"] as? Bool
            let start = double(args["start"])
            let dur = double(args["duration"])
            if col != nil || intensity != nil || shadows != nil || start != nil || dur != nil {
                model.mutate { q in
                    if let i = q.index(of: id) {
                        if let start { q.clips[i].start = max(0, start) }
                        if let dur { q.clips[i].duration = max(0.1, dur) }
                        if let col { q.clips[i].light3D?.color = col }
                        if let intensity { q.clips[i].light3D?.intensity = (intensity / 100).clamped(to: 0...5) }
                        if let shadows { q.clips[i].light3D?.castsShadows = shadows }
                    }
                }
            }
            return json(clipsJSON([id], now()))

        case "add_null_3d":
            let id = model.addNullObject3D()
            let start = double(args["start"])
            let dur = double(args["duration"])
            if start != nil || dur != nil {
                model.mutate { q in
                    if let i = q.index(of: id) {
                        if let start { q.clips[i].start = max(0, start) }
                        if let dur { q.clips[i].duration = max(0.1, dur) }
                    }
                }
            }
            return json(clipsJSON([id], now()))

        case "align_clips":
            guard let raw = args["clip_ids"] as? [String], !raw.isEmpty else {
                throw MCPToolError("clip_ids must be a non-empty array of clip ids.")
            }
            let ids = try raw.map { s -> UUID in
                guard let id = UUID(uuidString: s), p.clip(id) != nil else { throw MCPToolError("No clip with id \(s).") }
                return id
            }
            let aStr = (args["alignment"] as? String)?.lowercased() ?? ""
            let align: EditorModel.ClipAlignment = switch aStr {
            case "left": .left
            case "center_h", "centerh": .centerH
            case "right": .right
            case "top": .top
            case "center_v", "centerv": .centerV
            case "bottom": .bottom
            case "center_frame", "center", "centerboth": .centerBoth
            default: throw MCPToolError("alignment is left, center_h, right, top, center_v, bottom or center_frame.")
            }
            let safe = args["to_safe_margin"] as? Bool
            model.alignClips(ids, align, toSafeMargin: safe)
            return json(clipsJSON(ids, now()))

        case "distribute_clips":
            guard let raw = args["clip_ids"] as? [String], raw.count >= 3 else {
                throw MCPToolError("distribute_clips needs at least 3 clip_ids.")
            }
            let ids = try raw.map { s -> UUID in
                guard let id = UUID(uuidString: s), p.clip(id) != nil else { throw MCPToolError("No clip with id \(s).") }
                return id
            }
            let axisStr = (args["axis"] as? String)?.lowercased() ?? ""
            let axis: EditorModel.ClipDistribution = switch axisStr {
            case "horizontal", "h", "x": .horizontal
            case "vertical", "v", "y": .vertical
            default: throw MCPToolError("axis is horizontal or vertical.")
            }
            model.distributeClips(ids, axis)
            return json(clipsJSON(ids, now()))

        case "set_keyframes":
            let c = try clipArg(args, p)
            guard let list = args["keyframes"] as? [[String: Any]], !list.isEmpty else {
                throw MCPToolError("keyframes must be a non-empty array of {property, time, value, ease} objects.")
            }
            var ops: [(key: String, time: Double?, value: Double?, ease: KeyEase?, remove: Bool, clear: Bool)] = []
            for item in list {
                guard let rawProp = item["property"] as? String, !rawProp.isEmpty else {
                    throw MCPToolError("Each keyframe needs a property name.")
                }
                let resolvedKey: String = {
                    if rawProp.hasPrefix("fx:") {
                        let rest = String(rawProp.dropFirst(3))
                        let parts = rest.split(separator: ".", maxSplits: 1).map(String.init)
                        if parts.count == 2, let inst = (c.fx ?? []).first(where: { $0.kind == parts[0] }) {
                            return ClipAnim.fxKey(inst.id, parts[1])
                        }
                    }
                    return rawProp
                }()
                let clear = item["clear"] as? Bool == true
                let remove = item["remove"] as? Bool == true
                let t = double(item["time"])
                let v = double(item["value"])
                let ease = (item["ease"] as? String).flatMap(KeyEase.init(rawValue:))
                if !clear && t == nil { throw MCPToolError("Keyframe for '\(rawProp)' needs time (timeline seconds).") }
                if !clear && !remove && v == nil { throw MCPToolError("Keyframe for '\(rawProp)' needs value.") }
                ops.append((resolvedKey, t, v, ease, remove, clear))
            }
            let capturedOps = ops
            try await perform([.change(c.id, "Keyframes") { q in
                guard let i = q.index(of: c.id) else { return }
                for op in capturedOps {
                    if op.clear {
                        q.clips[i].clearTrack(op.key)
                    } else if op.remove, let t = op.time {
                        q.clips[i].removeKey(op.key, at: t)
                    } else if let t = op.time, let v = op.value {
                        q.clips[i].setKey(op.key, v, at: t, ease: op.ease)
                    }
                }
            }], model, who, draft)
            return json(clipsJSON([c.id], now()))

        case "set_title_style":
            let c = try clipArg(args, p)
            guard c.kind == .text else { throw MCPToolError("That clip isn't a title.") }
            var font: String?
            if let f = (args["font"] as? String)?.trimmingCharacters(in: .whitespaces) {
                if f.lowercased() == "system" || f.isEmpty {
                    font = ""
                } else {
                    guard let family = NSFontManager.shared.availableFontFamilies.first(where: { $0.caseInsensitiveCompare(f) == .orderedSame }) else {
                        throw MCPToolError("\(f) isn't installed on this Mac. Try System, Helvetica Neue, Futura, Avenir Next, Georgia or Didot.")
                    }
                    font = family
                }
            }
            let color = try colorArg(args["color"])
            let words = args["text"] as? String
            let size = double(args["size"]).map { $0.clamped(to: 12...600) }
            let bold = args["bold"] as? Bool
            let x = double(args["x"]).map { $0.clamped(to: 0...1) }, y = double(args["y"]).map { $0.clamped(to: 0...1) }
            let outlineOn = args["outline"] as? Bool, outlineColor = try colorArg(args["outline_color"])
            let outlineWidth = double(args["outline_width"]).map { $0.clamped(to: 1...40) }
            let shadowOn = args["shadow"] as? Bool, shadowColor = try colorArg(args["shadow_color"])
            let shadowOpacity = double(args["shadow_opacity"]).map { $0.clamped(to: 0...1) }
            let shadowBlur = double(args["shadow_blur"]).map { $0.clamped(to: 0...60) }
            let shadowDistance = double(args["shadow_distance"]).map { $0.clamped(to: 0...60) }
            var animSet = false
            var animValue: TextAnim?
            if let o = args["animation"] as? [String: Any] { animValue = try textAnimArg(o, base: c.text.animation); animSet = true }
            let outlineSet = outlineOn != nil || outlineColor != nil || outlineWidth != nil
            let shadowSet = shadowOn != nil || shadowColor != nil || shadowOpacity != nil || shadowBlur != nil || shadowDistance != nil
            guard font != nil || color != nil || words != nil || size != nil || bold != nil || x != nil || y != nil || outlineSet || shadowSet || animSet else {
                throw MCPToolError("Give at least one of text, font, size, bold, color, x, y, outline…, shadow…, animation.")
            }
            var edits: [MagicEdit] = []
            if let words { edits.append(.type(c.id, words)) }
            edits.append(.change(c.id, "Title style") { q in
                guard let i = q.index(of: c.id) else { return }
                if let font { q.clips[i].text.fontName = font }
                if let color { q.clips[i].text.color = color }
                if let size { q.clips[i].text.size = size }
                if let bold { q.clips[i].text.bold = bold }
                if let x { q.clips[i].text.x = x }
                if let y { q.clips[i].text.y = y }
                if animSet { q.clips[i].text.animation = animValue }
                if outlineSet {
                    var o = q.clips[i].text.outline ?? TextOutline()
                    o.on = outlineOn ?? true
                    if let outlineColor { o.color = outlineColor }
                    if let outlineWidth { o.width = outlineWidth }
                    q.clips[i].text.outline = o
                }
                if shadowSet {
                    var s = q.clips[i].text.shadow ?? TextShadow()
                    s.on = shadowOn ?? true
                    if let shadowColor { s.color = shadowColor }
                    if let shadowOpacity { s.opacity = shadowOpacity }
                    if let shadowBlur { s.blur = shadowBlur }
                    if let shadowDistance { s.distance = shadowDistance }
                    q.clips[i].text.shadow = s
                }
            })
            try await perform(edits, model, who, draft)
            return json(clipsJSON([c.id], now()))

        case "freeze_frame":
            let c = try clipArg(args, p)
            guard c.kind == .video, !c.isFreeze else { throw MCPToolError("Freeze frames are made from a video clip.") }
            let t = p.snapFrame(double(args["at"]) ?? (c.start + c.duration / 2))
            guard t > c.start, t < c.end else { throw MCPToolError("at has to be inside the clip (\(round3(c.start))…\(round3(c.end))).") }
            let hold = max(1 / p.fps, double(args["seconds"]) ?? 2)
            var source = c.sourceTime(at: t)
            if c.playsBackwards, let length = p.asset(c.assetID)?.duration { source = max(0, length - source - 0.001) }
            let made = UUID()
            try await perform([.change(c.id, "Freeze") { q in
                let group = q.linked([c.id])
                _ = q.split(ids: group, at: t)
                let tracks = Set(q.clips.filter { group.contains($0.id) }.map(\.trackID))
                var shifting = Set(q.clips.filter { tracks.contains($0.trackID) && $0.start >= t - 1e-6 }.map(\.id))
                shifting = q.unlocked(q.linked(shifting))
                for i in q.clips.indices where shifting.contains(q.clips[i].id) { q.clips[i].start += hold }
                var f = Clip(trackID: c.trackID, kind: .video, assetID: c.assetID, start: t, duration: hold, sourceStart: source)
                f.id = made
                f.freeze = true
                f.grade = c.grade
                f.transform = c.transform
                q.clips.append(f)
                q.resolveOverlaps(keeping: shifting.union([f.id]))
            }], model, who, draft)
            return json(clipsJSON([made], now()))

        case "reverse_clip":
            let c = try clipArg(args, p)
            guard c.playsSource, c.reversedFrom == nil else { throw MCPToolError("Only video and sound from a file can be reversed.") }
            let group = p.unlocked(p.linked([c.id]))
            let backwards = !c.playsBackwards
            for m in p.clips where group.contains(m.id) && m.kind == .audio && backwards {
                if let id = m.assetID { model.media.prepareReversedAudio(id) }
            }
            try await perform([.change(c.id, backwards ? "Reverse" : "Forwards") { q in
                for i in q.clips.indices where group.contains(q.clips[i].id) && q.clips[i].playsSource && q.clips[i].reversedFrom == nil {
                    guard let length = q.asset(q.clips[i].assetID)?.duration else { continue }
                    let m = q.clips[i]
                    q.clips[i].sourceStart = max(0, length - (m.sourceStart + m.sourceLength))
                    q.clips[i].ramp = m.ramp?.mirrored(length: length)
                    q.clips[i].reversed = backwards ? true : nil
                }
            }], model, who, draft)
            return json(clipsJSON(Array(group), now()))

        case "detach_audio":
            let c = try clipArg(args, p)
            guard c.linkID != nil else { throw MCPToolError("That clip isn't linked to anything.") }
            let group = p.linked([c.id])
            try await perform([.change(c.id, "Detach") { q in q.unlink(ids: group) }], model, who, draft)
            return json(clipsJSON(Array(group), now()))

        case "duplicate_clip":
            let c = try clipArg(args, p)
            let group = p.clips.filter { p.linked([c.id]).contains($0.id) }
            let t0 = group.map(\.start).min() ?? c.start
            let at = p.snapFrame(max(0, double(args["start"]) ?? (group.map(\.end).max() ?? c.end)))
            var links: [UUID: UUID] = [:]
            let copies = group.map { original -> Clip in
                var n = original
                n.id = UUID()
                if let l = n.linkID { if links[l] == nil { links[l] = UUID() }; n.linkID = links[l] }
                n.start = at + (original.start - t0)
                return n
            }
            try await perform([.place(copies, asset: c.assetID)], model, who, draft)
            return json(clipsJSON(copies.map(\.id), now()))

        case "set_track":
            guard let tn = args["track"] as? String else { throw MCPToolError("track is needed (V1, A1…).") }
            let isVideo = tn.uppercased().hasPrefix("V")
            let kind: TrackKind = isVideo ? .video : .audio
            let n = tn.uppercased().trimmingCharacters(in: .whitespaces)
            guard let i = Int(n.dropFirst()), i >= 1, i <= p.tracks(kind).count else { throw MCPToolError("There's no \(tn).") }
            let id = p.tracks(kind)[i - 1].id
            let hidden = args["hidden"] as? Bool, muted = args["muted"] as? Bool, solo = args["solo"] as? Bool, locked = args["locked"] as? Bool
            let gain = double(args["gain_db"]).map { $0.clamped(to: -60...12) }
            let duckDB = double(args["duck_db"]).map { $0.clamped(to: -60...0) }
            var duck: UUID??
            if let u = args["duck_under"] as? String {
                if u.isEmpty { duck = .some(nil) }
                else {
                    guard !isVideo, let n = Int(u.uppercased().dropFirst()), u.uppercased().hasPrefix("A"), n >= 1, n <= p.tracks(.audio).count,
                          p.tracks(.audio)[n - 1].id != id else { throw MCPToolError("duck_under is another audio track (A1…), on an audio track.") }
                    duck = .some(p.tracks(.audio)[n - 1].id)
                }
            }
            guard hidden != nil || muted != nil || solo != nil || locked != nil || gain != nil || duck != nil || duckDB != nil else {
                throw MCPToolError("Give hidden, muted, solo, locked, gain_db, duck_under or duck_db.")
            }
            try await perform([.change(nil, "Track") { q in
                func edit(_ t: inout Track) {
                    if let hidden { t.hidden = hidden }
                    if let muted { t.muted = muted }
                    if let solo { t.solo = solo }
                    if let locked { t.locked = locked }
                    if let gain { t.gainDB = gain }
                    if let duck { t.duckUnder = duck }
                    if let duckDB { t.duckDB = duckDB }
                }
                if let j = q.videoTracks.firstIndex(where: { $0.id == id }) { edit(&q.videoTracks[j]) }
                if let j = q.audioTracks.firstIndex(where: { $0.id == id }) { edit(&q.audioTracks[j]) }
            }], model, who, draft)
            let t = now().tracks(kind)[i - 1]
            return json(["track": n, "hidden": t.hidden, "muted": t.muted, "solo": t.solo, "locked": t.locked, "gain_db": round3(t.gainDB)])

        case "add_solid":
            let color = try colorArg(args["color"]) ?? .black
            let start = p.snapFrame(max(0, double(args["start"]) ?? 0))
            let length = p.snapFrame(max(1 / p.fps, double(args["duration"]) ?? 3))
            var edits: [MagicEdit] = []
            let track: UUID
            if let tn = args["track"] as? String {
                track = try trackArg(tn, p, kind: .video)
            } else if let free = p.videoTracks.first(where: { t in !t.locked && !p.clips.contains { $0.trackID == t.id && $0.start < start + length && $0.end > start } }) {
                track = free.id
            } else {
                track = UUID()
                edits.append(addTrackEdit(.video, id: track))
            }
            var solid = Clip(trackID: track, kind: .solid, start: start, duration: length)
            solid.color = color
            if let o = args["shape"] as? [String: Any] { solid.shape = try shapeArg(o, base: ShapeSpec()) }
            if let o = args["particles"] as? [String: Any] { solid.particles = try particlesArg(o, base: ParticleSpec()) }
            edits.append(.place([solid], asset: nil))
            try await perform(edits, model, who, draft)
            return json(clipsJSON([solid.id], now()))

        case "set_solid_color":
            let c = try clipArg(args, p)
            guard c.kind == .solid else { throw MCPToolError("That clip isn't a solid.") }
            guard let color = try colorArg(args["color"]) else { throw MCPToolError("color is needed, like #000000.") }
            try await perform([.change(c.id, "Color") { q in if let i = q.index(of: c.id) { q.clips[i].color = color } }], model, who, draft)
            return json(clipsJSON([c.id], now()))

        case "set_track_target":
            let c = try clipArg(args, p)
            guard c.kind == .video else { throw MCPToolError("Only a video clip can be tracked.") }
            let x = try numArg(args, "x"), y = try numArg(args, "y")
            let size = double(args["size"]) ?? 0.12
            model.setTrackTarget(c.id) { t in
                t.x = x.clamped(to: 0...1)
                t.y = y.clamped(to: 0...1)
                t.size = size.clamped(to: TrackData.sizeRange)
            }
            return json(["target": ["x": round3(x), "y": round3(y), "size": round3(size)]])

        case "track_point":
            let c = try clipArg(args, p)
            guard c.kind == .video else { throw MCPToolError("Only a video clip can be tracked.") }
            let note = await model.runTrack(c.id)
            return text(note)

        case "analyze_camera":
            if draft != nil { throw MCPToolError("The camera analysis isn't available while making a Magic edit.") }
            let c = try clipArg(args, p)
            guard c.kind == .video else { throw MCPToolError("Only a video clip has a camera to measure.") }
            let report = await model.runPlanarTrack(c.id)
            return text(report)

        case "apply_camera_track":
            if draft != nil { throw MCPToolError("The camera analysis isn't available while making a Magic edit.") }
            let c = try clipArg(args, p)
            guard let tr = c.track, tr.isTracked else {
                throw MCPToolError("That clip isn't analysed yet: run analyze_camera on it first.")
            }
            let stabilize = (args["stabilize"] as? Bool) ?? true
            var targets: [UUID] = []
            if let raw = args["clip_ids"] as? [String] {
                for s in raw {
                    guard let id = UUID(uuidString: s), p.clip(id) != nil else {
                        throw MCPToolError("No clip with id \(s). get_project has them.")
                    }
                    targets.append(id)
                }
            }
            if !stabilize && targets.isEmpty {
                throw MCPToolError("Give the clips to attach the movement to, or stabilize the analysed clip.")
            }
            let report = model.applyTrack(from: c.id, to: targets, stabilize: stabilize)
            return text(report)

        case "set_light":
            let targetClip: Clip? = if let cid = args["clip_id"] as? String, !cid.isEmpty {
                try clipArg(args, p)
            } else { nil }
            if let tc = targetClip, tc.kind != .light {
                throw MCPToolError("clip_id \(tc.id.uuidString) is not a 3D light layer.")
            }
            var luz = targetClip?.light3D ?? p.light3D ?? Light3DData()
            if let b = args["enabled"] as? Bool { luz.enabled = b }
            if let lt = (args["light_type"] as? String)?.lowercased() {
                luz.kind = switch lt {
                case "spot": .spot
                case "directional", "parallel": .directional
                case "ambient": .ambient
                default: .point
                }
            }
            if let col = try colorArg(args["color"]) { luz.color = col }
            if let v = double(args["pos_x"]) { luz.posX = v.clamped(to: -100000...100000) }
            if let v = double(args["pos_y"]) { luz.posY = v.clamped(to: -100000...100000) }
            if let v = double(args["pos_z"]) { luz.posZ = v.clamped(to: -100000...100000) }
            if let v = double(args["target_x"]) { luz.targetX = v.clamped(to: -100000...100000) }
            if let v = double(args["target_y"]) { luz.targetY = v.clamped(to: -100000...100000) }
            if let v = double(args["target_z"]) { luz.targetZ = v.clamped(to: -100000...100000) }
            if let v = double(args["intensity"]) { luz.intensity = (v / 100).clamped(to: 0...5) }
            if let v = double(args["ambient"]) { luz.ambient = (v / 100).clamped(to: 0...1) }
            if let v = double(args["specular"]) { luz.specular = (v / 100).clamped(to: 0...2) }
            if let v = double(args["shininess"]) { luz.shininess = v.clamped(to: 1...256) }
            if let v = double(args["cone_angle"]) { luz.coneAngle = v.clamped(to: 5...175) }
            if let v = double(args["cone_feather"]) { luz.coneFeather = v.clamped(to: 0...100) }
            if let f = (args["falloff"] as? String)?.lowercased() {
                luz.falloff = switch f {
                case "smooth": .smooth
                case "inversesquare", "inverse_square": .inverseSquareClamped
                default: Light3DData.Falloff.none
                }
            }
            if let v = double(args["falloff_radius"]) { luz.falloffRadius = max(1, v) }
            if let v = double(args["falloff_distance"]) { luz.falloffDistance = max(1, v) }
            if let b = args["casts_shadows"] as? Bool { luz.castsShadows = b }
            if let v = double(args["shadow_darkness"]) { luz.shadowDarkness = (v / 100).clamped(to: 0...1) }
            if let pid = args["parent_id"] as? String {
                luz.parentID = pid.isEmpty ? nil : UUID(uuidString: pid)
            }
            let laLuz = luz
            if let tc = targetClip {
                try await perform([.change(tc.id, "Light Layer") { q in
                    if let i = q.index(of: tc.id) { q.clips[i].light3D = laLuz }
                }], model, who, draft)
            } else {
                try await perform([.change(nil, "Light") { q in q.light3D = laLuz }], model, who, draft)
            }
            return json(["light": ["clip_id": targetClip == nil ? NSNull() as Any : targetClip!.id.uuidString as Any,
                                   "enabled": laLuz.enabled, "kind": laLuz.effectiveKind.rawValue,
                                   "color": hex(laLuz.effectiveColor),
                                   "pos": [laLuz.posX, laLuz.posY, laLuz.posZ],
                                   "intensity": laLuz.intensity, "ambient": laLuz.ambient,
                                   "specular": laLuz.specular, "shininess": laLuz.shininess,
                                   "casts_shadows": laLuz.effectiveCastsShadows]])

        case "set_parent":
            let c = try clipArg(args, p)
            var padre: UUID?
            if let s = args["parent_id"] as? String, !s.trimmingCharacters(in: .whitespaces).isEmpty {
                guard let id = UUID(uuidString: s), let pc = p.clip(id) else {
                    throw MCPToolError("No clip with id \(s). get_project has them.")
                }
                guard pc.id != c.id else { throw MCPToolError("A clip cannot be its own parent.") }
                // Un padre no puede ser descendiente del hijo: eso ya sería un bucle.
                if ParentChain.of(pc, in: p).nodes.contains(where: { $0.id == c.id }) {
                    throw MCPToolError("\(p.name(of: c)) is already an ancestor of \(p.name(of: pc)); that would be a loop.")
                }
                padre = id
            }
            try await perform([.change(c.id, "Parent") { q in
                if let i = q.index(of: c.id) {
                    var l = q.clips[i].layer3D ?? Layer3D()
                    l.parentID = padre
                    if padre != nil { l.is3D = true }
                    q.clips[i].layer3D = l
                }
            }], model, who, draft)
            return json(clipsJSON([c.id], now()))

        case "remove_camera_track":
            if draft != nil { throw MCPToolError("The camera analysis isn't available while making a Magic edit.") }
            let c = try clipArg(args, p)
            guard c.track != nil else { throw MCPToolError("That clip has no camera analysis to remove.") }
            model.removeTracking(c.id)
            return text("Removed the camera analysis of \(p.name(of: c)).")

        // MARK: The catalogues, the window, the projects, the settings and Magic

        case "list_effects":
            return json(MCPCatalog.effects())
        case "list_shapes":
            return json(MCPCatalog.shapes())
        case "list_text_presets":
            return json(MCPCatalog.textPresets())
        case "list_particles":
            return json(MCPCatalog.particles())
        case "list_transitions":
            return json(MCPCatalog.transitions())
        case "list_stylize":
            return json(MCPCatalog.stylize())
        case "list_blend_modes":
            return json(MCPCatalog.blendModes())
        case "list_export_formats":
            return json(MCPCatalog.exportFormats())

        case "get_ui":
            return json(MCPApp.uiJSON(model))
        case "set_ui":
            try MCPApp.applyUI(args, model)
            return json(MCPApp.uiJSON(model))

        case "new_project":
            return json(MCPApp.newProject(args, model))
        case "open_project":
            return json(try MCPApp.openProject(args))
        case "save_project_as":
            return json(try MCPApp.saveProjectAs(args, model))
        case "package_project":
            return json(try MCPApp.packageProject(args, model))
        case "list_projects":
            return json(MCPApp.projectsJSON(model))
        case "close_project":
            // The guard comes first: closeProject() asks the person in a modal panel when there's work without saving.
            return json(try MCPApp.closeProject(args, model))

        case "clear_recents":
            return json(MCPApp.clearRecents(model))

        case "close_tab":
            return json(try MCPApp.closeTab(args, model))

        case "get_settings":
            return json(MCPApp.settingsJSON(languages: await Transcripts.supportedLanguages().map(\.identifier).sorted()))
        case "set_settings":
            let languages = await Transcripts.supportedLanguages().map(\.identifier).sorted()
            if let l = args["speech_language"] as? String, !l.isEmpty, !languages.contains(l) {
                throw MCPToolError("This Mac can't transcribe \(l). get_settings lists speech_languages.")
            }
            try MCPApp.applySettings(args)
            return json(MCPApp.settingsJSON(languages: languages))

        case "magic":
            if (args["action"] as? String) == "stop" { return json(MCPApp.stopMagic()) }
            return json(MCPApp.magicJSON())

        case "precompose":
            if draft != nil { throw MCPToolError("precompose isn't available while making a Magic edit.") }
            var ids: Set<UUID> = []
            if let list = args["clip_ids"] as? [String], !list.isEmpty {
                for s in list {
                    guard let u = UUID(uuidString: s), model.project.clip(u) != nil else {
                        throw MCPToolError("No clip with id \(s).")
                    }
                    ids.insert(u)
                }
            } else {
                ids = model.selection
            }
            guard !ids.isEmpty else { throw MCPToolError("Select at least one clip or pass clip_ids to precompose.") }
            guard let res = model.precomposeSelected(clipIDs: ids, name: args["name"] as? String) else {
                throw MCPToolError("Could not pre-compose the given clips.")
            }
            return json([
                "composition_id": res.comp.id.uuidString,
                "composition_name": res.comp.name,
                "clip_id": res.clip.id.uuidString,
                "start": round3(res.clip.start),
                "duration": round3(res.clip.duration),
            ])

        case "list_compositions":
            let p = now()
            var out: [[String: Any]] = [[
                "id": "main",
                "name": "Main Comp",
                "active": p.activeCompID == nil,
                "clips": p.activeCompID == nil ? p.clips.count : (p.mainCompSnapshot?.clips.count ?? 0),
                "duration": round3(p.activeCompID == nil ? p.duration : (p.mainCompSnapshot?.duration ?? 0)),
            ]]
            for c in p.compositions ?? [] {
                let isActive = p.activeCompID == c.id
                out.append([
                    "id": c.id.uuidString,
                    "name": c.name,
                    "active": isActive,
                    "clips": isActive ? p.clips.count : c.clips.count,
                    "duration": round3(isActive ? p.duration : c.duration),
                ])
            }
            return json(["active": p.activeCompID?.uuidString ?? "main", "compositions": out])

        case "switch_composition":
            if draft != nil { throw MCPToolError("switch_composition isn't available while making a Magic edit.") }
            if args["create"] as? Bool == true {
                let comp = model.createComposition(name: args["name"] as? String)
                return json(["active": comp.id.uuidString, "name": comp.name])
            }
            guard let target = (args["target"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !target.isEmpty else {
                throw MCPToolError("Pass target ('main', composition id, or composition name) or create: true.")
            }
            if target.lowercased() == "main" || target.lowercased() == "main comp" {
                model.openComposition(nil)
                return json(["active": "main", "name": "Main Comp"])
            }
            let comps = model.project.compositions ?? []
            let match = comps.first { $0.id.uuidString.caseInsensitiveCompare(target) == .orderedSame }
                ?? comps.first { $0.name.caseInsensitiveCompare(target) == .orderedSame }
            guard let found = match else {
                throw MCPToolError("Composition '\(target)' not found. Use list_compositions to see available ids/names.")
            }
            model.openComposition(found.id)
            return json(["active": found.id.uuidString, "name": found.name])

        case "rename_composition":
            if draft != nil { throw MCPToolError("rename_composition isn't available while making a Magic edit.") }
            let comp = try namedComposition(args, model.project)
            guard let newName = args["name"] as? String, model.renameComposition(comp.id, to: newName) else {
                throw MCPToolError("Pass a non-empty name.")
            }
            return json(["id": comp.id.uuidString, "name": model.project.composition(comp.id)?.name ?? newName])

        case "delete_composition":
            if draft != nil { throw MCPToolError("delete_composition isn't available while making a Magic edit.") }
            let comp = try namedComposition(args, model.project)
            let uses = model.project.compositionUses(comp.id)
            guard model.deleteComposition(comp.id) else { throw MCPToolError("Could not delete the composition.") }
            return json(["deleted": comp.id.uuidString, "name": comp.name, "layers_removed": uses,
                         "active": model.project.activeCompID?.uuidString ?? "main"])

        case "reveal_properties":
            if draft != nil { throw MCPToolError("reveal_properties isn't available while making a Magic edit.") }
            return json(["tracks": try reveal(args, model).map(\.uuidString)])

        default:
            return nil
        }
    }

    /// La composición anidada que pide `target` (id o nombre); Main Comp no vale.
    private static func namedComposition(_ args: [String: Any], _ p: Project) throws -> Composition {
        let target = (args["target"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if ["main", "main comp"].contains(target.lowercased()) { throw MCPToolError("Main Comp can't be renamed or deleted.") }
        let comps = p.compositions ?? []
        let match = comps.first { $0.id.uuidString.caseInsensitiveCompare(target) == .orderedSame }
            ?? comps.first { $0.name.caseInsensitiveCompare(target) == .orderedSame }
        guard let found = match else { throw MCPToolError("Composition '\(target)' not found. Use list_compositions.") }
        return found
    }

    private static func reveal(_ args: [String: Any], _ model: EditorModel) throws -> [UUID] {
        let raw = args["mode"] as? String ?? ""
        let mode = TrackReveal.Mode(rawValue: raw)
        guard mode != nil || raw == "none" else { throw MCPToolError("Unknown mode '\(raw)'.") }
        var ids: Set<UUID> = []
        for s in args["clip_ids"] as? [String] ?? [] {
            guard let u = UUID(uuidString: s), model.project.clip(u) != nil else { throw MCPToolError("No clip with id \(s).") }
            ids.insert(u)
        }
        if ids.isEmpty { ids = model.selection }
        if ids.isEmpty { return model.setReveal(mode, tracks: model.project.videoTracks.map(\.id)) }
        return model.setReveal(mode, clips: ids)
    }
}
