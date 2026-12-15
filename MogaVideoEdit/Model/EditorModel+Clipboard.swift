import SwiftUI
import AppKit
import AVFoundation
import Combine
import UniformTypeIdentifiers

// Split out of EditorModel.swift (no behaviour change): Clipboard
extension EditorModel {
    // MARK: Copy, paste, duplicate

    // MARK: Copy and paste properties


    /// The picked clip to copy from: one clip (a video and its own sound count as one).
    var propertiesSource: (picture: Clip?, sound: Clip?)? {
        let picked = project.clips.filter { selection.contains($0.id) }
        guard Set(picked.map { $0.linkID ?? $0.id }).count == 1, let first = picked.first else { return nil }
        let picture = picked.first { $0.kind != .audio }
        let sound = picked.first { $0.kind == .audio } ?? (picture == nil ? first : nil)
        return (picture, sound)
    }

    var canCopyProperties: Bool { propertiesSource != nil }
    var canPasteProperties: Bool { copiedProperties != nil && !project.unlocked(selection).isEmpty }

    func copyProperties() {
        guard let s = propertiesSource else { return }
        copiedProperties = s
    }

    /// Everything about how a clip looks and sounds onto every picked clip it fits, as one undo step: Transform, Color,
    /// Hue/Saturation, Levels, Mask, Green Screen, fades and volume. Not speed (it would change lengths) or transitions.
    func pasteProperties() {
        guard let copied = copiedProperties else { return }
        let ids = project.unlocked(selection)
        guard !ids.isEmpty else { return }
        mutate { p in
            for i in p.clips.indices where ids.contains(p.clips[i].id) {
                var c = p.clips[i]
                if c.kind == .audio {
                    guard let s = copied.sound else { continue }
                    c.gainDB = s.gainDB
                    c.fadeIn = min(s.fadeIn, c.duration); c.fadeOut = min(s.fadeOut, c.duration)
                    c.fadeInCurve = s.fadeInCurve; c.fadeOutCurve = s.fadeOutCurve
                    c.voiceIsolation = s.voiceIsolation
                } else if let s = copied.picture {
                    c.fadeIn = min(s.fadeIn, c.duration); c.fadeOut = min(s.fadeOut, c.duration)
                    c.fadeInCurve = s.fadeInCurve; c.fadeOutCurve = s.fadeOutCurve
                    if c.isTransformable, s.isTransformable {
                        c.transform = s.transform
                        c.mask = s.mask
                    }
                    let footage = c.kind == .video || c.kind == .image
                    if footage, s.kind == .video || s.kind == .image {
                        c.grade = s.grade
                        c.hueSaturation = s.hueSaturation
                        c.levels = s.levels
                        c.greenScreen = s.greenScreen
                    }
                }
                p.clips[i] = c
            }
        }
    }

    /// The picked clips that have anything to reset, or an effect to remove.
    var canResetProperties: Bool {
        project.clips.contains { c in
            selection.contains(c.id) && (c.transform.map { !$0.isIdentity } ?? false || c.fadeIn > 0 || c.fadeOut > 0
                || c.gainDB != 0 || c.grade.map { !$0.isNeutral } ?? false || c.hueSaturation.map { !$0.isNeutral } ?? false
                || c.levels.map { !$0.isNeutral } ?? false || c.mask.map { $0 != ClipMask() } ?? false
                || c.greenScreen.map { $0 != ChromaKey() } ?? false || c.voiceIsolation.map { $0 != VoiceIsolation(on: $0.on) } ?? false)
        }
    }
    var canRemoveEffects: Bool {
        project.clips.contains { c in
            selection.contains(c.id) && (c.grade != nil || c.hueSaturation != nil || c.levels != nil || c.mask != nil
                || c.greenScreen != nil || c.dropShadow != nil || c.voiceIsolation != nil || c.stylize != nil || !(c.fx ?? []).isEmpty || c.anim != nil || c.blend != nil)
        }
    }

    /// Every picked clip back to how a new one starts, keeping the effects it has (at their starting values).
    func resetProperties() {
        let ids = project.unlocked(selection)
        mutate { p in
            for i in p.clips.indices where ids.contains(p.clips[i].id) {
                var c = p.clips[i]
                c.transform = nil
                c.fadeIn = 0; c.fadeOut = 0
                c.gainDB = 0
                if c.grade != nil { c.grade = ColorGrade() }
                if c.hueSaturation != nil { c.hueSaturation = HueSaturation() }
                if c.levels != nil { c.levels = LevelsAdjust() }
                if c.mask != nil { c.mask = ClipMask() }
                if c.greenScreen != nil { c.greenScreen = ChromaKey() }
                if c.voiceIsolation != nil { c.voiceIsolation = VoiceIsolation() }
                p.clips[i] = c
            }
        }
    }

    func removeEffects() {
        let ids = project.unlocked(selection)
        mutate { p in
            for i in p.clips.indices where ids.contains(p.clips[i].id) {
                p.clips[i].grade = nil
                p.clips[i].hueSaturation = nil
                p.clips[i].levels = nil
                p.clips[i].mask = nil
                p.clips[i].greenScreen = nil
                p.clips[i].dropShadow = nil
                p.clips[i].stylize = nil
                p.clips[i].fx = nil; p.clips[i].anim = nil; p.clips[i].blend = nil
                p.clips[i].voiceIsolation = nil
            }
        }
    }


    /// Copied clips, shared by every open project so they can be pasted into another tab.
    struct Clipboard {
        /// Times measured from the earliest of them.
        var clips: [Clip] = []
        /// The media they play, so a project that hasn't got it can add it.
        var assets: [MediaAsset] = []
        /// Each clip's track by its place (V1 is 0), for pasting into another project.
        var trackIndex: [UUID: Int] = [:]
        /// The project they came from (its editor), where tracks are matched by id.
        weak var source: EditorModel?
    }
    static var clipboard = Clipboard()
    var clipboard: [Clip] { Self.clipboard.clips }

    // MARK: Copy and paste grade

    /// A clip's grade: its Color, Hue/Saturation and Levels together (what "Graded" on the timeline means).
    struct GradeCopy: Equatable {
        var color: ColorGrade?
        var hueSaturation: HueSaturation?
        var levels: LevelsAdjust?
        var isEmpty: Bool { color == nil && hueSaturation == nil && levels == nil }
    }


    /// Selected clips that take a colour grade (video and photos: not sound, titles or solids), on unlocked tracks.
    var gradableSelection: [Clip] {
        let ids = project.unlocked(selection)
        return project.clips.filter { ids.contains($0.id) && ($0.kind == .video || $0.kind == .image) }
    }

    var canCopyGrade: Bool { gradableSelection.count == 1 }
    var canPasteGrade: Bool { copiedGrade != nil && !gradableSelection.isEmpty }

    /// Copies the selected clip's grade: its Color (look, adjustments, wheels), Hue/Saturation and Levels.
    func copyGrade() {
        guard let clip = gradableSelection.first else { return }
        copiedGrade = GradeCopy(color: clip.grade, hueSaturation: clip.hueSaturation, levels: clip.levels)
    }

    /// Gives every selected clip the copied grade, replacing theirs, as one undoable edit.
    func pasteGrade() {
        guard let copied = copiedGrade else { return }
        let ids = Set(gradableSelection.map(\.id))
        guard !ids.isEmpty else { return }
        mutate { p in
            for i in p.clips.indices where ids.contains(p.clips[i].id) {
                p.clips[i].grade = copied.color
                p.clips[i].hueSaturation = copied.hueSaturation
                p.clips[i].levels = copied.levels
            }
        }
    }

    var selectedForCopy: [Clip] {
        let ids = project.unlocked(project.linked(selection))
        return project.clips.filter { ids.contains($0.id) }
    }

    func copySelection() {
        let clips = selectedForCopy
        guard let t0 = clips.map(\.start).min() else { return }
        let used = Set(clips.compactMap(\.assetID) + clips.compactMap { $0.reversedFrom?.assetID })
        var index: [UUID: Int] = [:]
        for c in clips { index[c.id] = project.trackIndex(c.trackID, kind: c.kind.trackKind) }
        Self.clipboard = Clipboard(clips: clips.map { c in var c = c; c.start -= t0; return c },
                                   assets: project.assets.filter { used.contains($0.id) },
                                   trackIndex: index, source: self)
    }

    func cutSelection() {
        copySelection()
        deleteSelection()
    }

    /// Pastes at the playhead, on the same tracks, over whatever is there (like Premiere), and moves
    /// the playhead to the end of what was pasted.
    func paste() {
        let board = Self.clipboard
        guard !board.clips.isEmpty else { return }
        if board.source === self {
            let copies = placed(board.clips, at: playhead)
            insert(copies)
            if let end = copies.map(\.end).max() { seek(to: end) }
            return
        }
        // From another project: its media is found here by file, or added to Media (the same files on disk),
        // and its clips go on the tracks in the same places.
        commitLive()
        var map: [UUID: UUID] = [:]
        var added: [MediaAsset] = []
        for a in board.assets {
            if let here = project.assets.first(where: { $0.id == a.id || $0.path == a.path }) {
                map[a.id] = here.id
            } else {
                added.append(a)
                map[a.id] = a.id
            }
        }
        let clips = board.clips.map { original -> Clip in
            var c = original
            if let id = c.assetID { c.assetID = map[id] ?? id }
            if let r = c.reversedFrom { c.reversedFrom?.assetID = map[r.assetID] ?? r.assetID }
            let kind = c.kind.trackKind
            let tracks = project.tracks(kind)
            if let i = board.trackIndex[original.id], i < tracks.count, !tracks[i].locked {
                c.trackID = tracks[i].id
            } else {
                c.trackID = kind == .video ? TrackToken.newVideo : TrackToken.newAudio
            }
            return c
        }
        let copies = placed(clips, at: playhead)
        let ids = Set(copies.map(\.id))
        mutate { p in
            p.assets.append(contentsOf: added)
            p.clips.append(contentsOf: copies)
            p.materializeTokens()
            p.resolveOverlaps(keeping: ids)
        }
        selection = ids
        if let end = copies.map(\.end).max() { seek(to: end) }
        if !added.isEmpty {
            media.expect(added)
            Task {
                _ = await media.restore(added)
                objectWillChange.send()
                setNeedsRebuild()
            }
        }
    }

    /// Puts a copy of the selection straight after it, on the same tracks.
    func duplicateSelection() {
        let clips = selectedForCopy
        guard let t0 = clips.map(\.start).min(), let t1 = clips.map(\.end).max() else { return }
        insert(placed(clips.map { c in var c = c; c.start -= t0; return c }, at: t1))
    }

    /// Fresh copies of clips (times relative to 0) placed at a time, with new ids and links kept
    /// between the copies. Copies whose track has gone or is locked land on an open track of their kind.
    func placed(_ clips: [Clip], at t: Double) -> [Clip] {
        var links: [UUID: UUID] = [:]
        var ids: [UUID: UUID] = [:]
        for c in clips { ids[c.id] = UUID() }
        // References between copied clips follow the copies; those to other clips stay.
        func copied(_ id: UUID?) -> UUID? { id.map { ids[$0] ?? $0 } }
        return clips.map { original in
            var c = original
            c.id = ids[original.id] ?? UUID()
            c.matteClipID = copied(c.matteClipID)
            if let p = c.layer3D?.parentID { c.layer3D?.parentID = copied(p) }
            if let p = c.camera3D?.parentID { c.camera3D?.parentID = copied(p) }
            if let p = c.light3D?.parentID { c.light3D?.parentID = copied(p) }
            if let l = c.linkID {
                if links[l] == nil { links[l] = UUID() }
                c.linkID = links[l]
            }
            c.start += t
            let token = c.trackID == TrackToken.newVideo || c.trackID == TrackToken.newAudio
            if !token, project.track(c.trackID) == nil || project.isLocked(c.trackID) {
                let kind = c.kind.trackKind
                c.trackID = project.tracks(kind).first { !$0.locked }?.id ?? (kind == .video ? TrackToken.newVideo : TrackToken.newAudio)
            }
            return c
        }
    }

    /// Sets every selected audio clip (or every audio clip, with none selected) to the same typical
    /// level, so quiet and loud recordings sit together. Clips without a waveform yet are left alone.
    func evenOutLevels() {
        let chosen = project.clips.filter { selection.contains($0.id) && $0.kind == .audio }
        let clips = (chosen.isEmpty ? project.clips.filter { $0.kind == .audio } : chosen).filter { !project.isLocked($0.trackID) }
        let gains = levelGains(of: clips)
        guard !gains.isEmpty else { return }
        mutate { p in
            for i in p.clips.indices {
                if let g = gains[p.clips[i].id] { p.clips[i].gainDB = g.clamped(to: -24...12) }
            }
        }
    }

    /// The clip gain that brings each audio clip to the same typical level, measured from its waveform
    /// (clips with no sound, or no waveform yet, are left out), clamped to the gain range.
    /// - Plain: every clip to -20 dB.
    /// - `matchOutput`: so they read the same on the output meters, each track's gain counted. The level
    ///   they meet at is the middle of where they play now, so the whole mix stays about as loud and each
    ///   clip moves as little as it can; none is turned up past 1 dB under full scale.
    func levelGains(of clips: [Clip], matchOutput: Bool = false) -> [UUID: Double] {
        var measured: [(clip: Clip, level: Double, peak: Double, track: Double)] = []
        for c in clips {
            guard let level = AudioLevels.envelopeDB(c, media: media) else { continue }
            let track = matchOutput ? project.track(c.trackID)?.gainDB ?? 0 : 0
            measured.append((c, level, AudioLevels.peakDB(c, media: media) ?? level, track))
        }
        guard !measured.isEmpty else { return [:] }
        let target: Double
        if matchOutput {
            let outputs = measured.map { $0.level + $0.clip.gainDB + $0.track }.sorted()
            let n = outputs.count
            target = n % 2 == 1 ? outputs[n / 2] : (outputs[n / 2 - 1] + outputs[n / 2]) / 2
        } else {
            target = -20
        }
        var gains: [UUID: Double] = [:]
        for m in measured {
            var g = target - m.level - m.track
            if matchOutput { g = min(g, -1 - m.peak - m.track) }
            gains[m.clip.id] = ((g * 10).rounded() / 10).clamped(to: -24...12)
        }
        return gains
    }

    /// Turns one audio track down while another has sound (music under a voice); nil stops it.
    func duck(_ track: UUID, under voice: UUID?, amount: Double? = nil) {
        mutate { p in
            p.updateTrack(track) { t in
                t.duckUnder = voice
                if let amount { t.duckDB = amount }
            }
        }
    }

    /// Sets (or with nil removes) the transition into a clip from the one before it.
    /// A change to the transition into each of several clips (unlocked ones), as one step.
    func setTransitions(into ids: Set<UUID>, _ change: @escaping (inout Transition?) -> Void) {
        let ids = project.unlocked(ids)
        mutate { p in
            for i in p.clips.indices where ids.contains(p.clips[i].id) { change(&p.clips[i].transitionIn) }
            p.makeRoomForTransitions(into: ids)
        }
    }

    func setTransition(into id: UUID, _ transition: Transition?) {
        mutate { p in
            if let i = p.index(of: id) { p.clips[i].transitionIn = transition }
            p.makeRoomForTransitions(into: [id])
        }
    }

    /// After a transition's length is dragged: room made for it where there isn't enough footage.
    func makeRoomForTransitions(into ids: Set<UUID>) {
        let ids = project.unlocked(ids)
        var p = project
        p.makeRoomForTransitions(into: ids)
        guard p != project else { return }
        mutate { $0.makeRoomForTransitions(into: ids) }
    }

    /// Puts a dissolve on the cut nearest the playhead, looking at selected clips first.
    /// A dissolve on the picked clips' cut nearest the playhead (either end of a picked clip).
    func addTransitionAtPlayhead() {
        guard let best = dissolveTarget else { return }
        setTransition(into: best.id, best.transitionIn ?? Transition())
    }

    var dissolveTarget: Clip? {
        let cuts = project.clips.filter { c in
            c.kind != .audio && !project.isLocked(c.trackID) && project.previous(touching: c) != nil
        }
        let selected = cuts.filter { c in
            selection.contains(c.id) || project.previous(touching: c).map { selection.contains($0.id) } ?? false
        }
        return selected.min(by: { abs($0.start - playhead) < abs($1.start - playhead) })
    }

    // MARK: What the Clip menu can do with what's picked

    var canAddDissolve: Bool { dissolveTarget != nil }
    var canDuplicate: Bool { !selectedForCopy.isEmpty }
    var canReverse: Bool { project.clips.contains { selection.contains($0.id) && $0.playsSource && !project.isLocked($0.trackID) } }
    var canFreezeFrame: Bool { freezeTarget != nil }
    var canDeleteSelected: Bool { !selection.isEmpty || !mediaSelection.isEmpty || !folderSelection.isEmpty || !incomingSelection.isEmpty || !captionSelection.isEmpty }
    /// Picked clips with sound to caption (or captions to remove).
    var canCaption: Bool { Transcripts.available && !project.captionTargets(selection).isEmpty }

    /// The Playback section back as it was: 100% with no ramp, and these clips' volume at 0 dB.
    func resetPlayback(volume: Set<UUID>) {
        let ids = project.linked(selection)
        let sticky = self.sticky
        mutate { p in
            p.retime(ids: ids, sticky: sticky) { c in
                c.speed = 1
                c.ramp = nil
            }
            for i in p.clips.indices where volume.contains(p.clips[i].id) { p.clips[i].gainDB = 0 }
        }
    }

    func setSpeed(_ speed: Double) {
        let ids = project.linked(selection)
        let sticky = self.sticky
        mutate { $0.setSpeed(ids: ids, speed: speed, sticky: sticky) }
    }

    func addTrack(_ kind: TrackKind) {
        mutate { p in _ = p.addTrack(kind) }
    }

    func removeTrack(_ id: UUID) {
        mutate { $0.removeTrack(id) }
    }

    func setSequence(width: Int, height: Int) {
        mutate { p in
            p.width = width
            p.height = height
            p.settingsLocked = true
        }
    }

    /// The video a "match sequence" command would use: the selected clip's, if it's a video clip.
    var matchableAsset: MediaAsset? {
        guard let clip = project.clips.first(where: { selection.contains($0.id) && $0.kind == .video }),
              let asset = project.asset(clip.assetID ?? UUID()), asset.width > 0 else { return nil }
        return asset
    }

    /// Whether the sequence already has a video's frame size and rate.
    func sequenceMatches(_ asset: MediaAsset) -> Bool {
        asset.width == project.width && asset.height == project.height && Self.standardFPS(asset.fps) == project.fps
    }

    /// Sets the sequence's frame size and rate to a video's (an undoable edit).
    func matchSequence(to asset: MediaAsset) {
        guard asset.kind == .video, asset.width > 0, asset.height > 0 else { return }
        // Frame size and rate only: HDR is picked by hand (Dynamic range), never by matching an iPhone clip.
        mutate { p in
            p.width = asset.width
            p.height = asset.height
            p.fps = Self.standardFPS(asset.fps)
            p.settingsLocked = true
        }
    }

    /// The sequence in HDR (HLG) or SDR (Rec.709), an undoable edit.
    func setHDR(_ on: Bool) {
        guard project.isHDR != on else { return }
        mutate { p in
            p.hdr = on ? true : nil
            p.settingsLocked = true
        }
    }

    func setFPS(_ fps: Double) {
        mutate { p in
            p.fps = fps
            p.settingsLocked = true
        }
    }

}
