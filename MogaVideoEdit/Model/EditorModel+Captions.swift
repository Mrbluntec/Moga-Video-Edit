import SwiftUI
import AppKit
import AVFoundation
import Combine
import UniformTypeIdentifiers

// Split out of EditorModel.swift (no behaviour change): Captions
extension EditorModel {
    // MARK: Captions

    /// The captions as they show: each captioned clip's words, in short phrases where they're said.
    var captionBlocks: [CaptionBlock] {
        guard project.captions != nil else { return [] }
        var h = Hasher()
        h.combine(project.captionedClips)
        h.combine(project.captionFixes)
        h.combine(transcriptVersion)
        // Which of their files have loaded: a project just opened has none yet, and its captions come in as they do.
        for c in project.captionedClips { h.combine(c.assetID.map { media.soundURL($0) != nil } ?? false) }
        let key = h.finalize()
        if let c = captionCache, c.key == key { return c.blocks }
        let blocks = CaptionLayout.blocks(project) { media.transcript($0.id) }
        captionCache = (key, blocks)
        return blocks
    }

    /// Clips that will have captions once what's said in them has been heard.
    var captionsWaiting: Bool {
        project.captionedClips.contains { c in
            guard let id = c.assetID, let url = media.soundURL(id) else { return false }
            let state = Transcripts.shared.state(for: url)
            return state == .waiting || state == .working
        }
    }

    /// Clip › Add Captions: the picked clips' speech, or with nothing picked, every clip of people
    /// talking (sound from video files, and voiceover tracks). Their transcripts are made first if needed.
    /// Returns how many clips were captioned.
    @discardableResult
    func addCaptions(to ids: Set<UUID>? = nil) -> Int {
        let picked = ids ?? selection
        // Everything picked (⌘A), or nothing: everyone talking, not the music.
        let everything = picked.isEmpty || picked.isSuperset(of: Set(project.clips.map(\.id)))
        let targets = project.unlocked(everything ? project.defaultCaptionTargets : project.captionTargets(picked))
        guard !targets.isEmpty else { return 0 }
        for c in project.clips where targets.contains(c.id) {
            if let id = c.assetID, let url = media.soundURL(id) { Transcripts.shared.make(url, soon: true) }
        }
        mutate { $0.addCaptions(targets) }
        return targets.count
    }

    /// Clip › Add Captions, or Remove Captions when the picked clips have them.
    var captionsMenuTitle: String { !selection.isEmpty && hasCaptions(selection) ? "Remove Captions" : "Add Captions" }

    func captionsFromMenu() {
        if !selection.isEmpty, hasCaptions(selection) { return removeCaptions() }
        guard addCaptions() == 0 else { return }
        let alert = MogaVideoEditAlert()
        alert.messageText = "Nothing to caption"
        alert.informativeText = selection.isEmpty
            ? "Captions come from what's said in clips of people talking. Add some to the timeline, or pick a clip with sound."
            : "The picked clips have no sound to caption."
        alert.runModal()
    }

    /// Takes captions off the picked clips (and what's linked to them).
    func removeCaptions(from ids: Set<UUID>? = nil) {
        let targets = project.captionTargets(ids ?? selection)
        guard !targets.isEmpty else { return }
        mutate { $0.removeCaptions(targets) }
    }

    func removeCaptionTrack() {
        captionSelection = []
        mutate { $0.removeCaptionTrack() }
    }

    /// Whether any of these clips (or what's linked to them) have captions.
    func hasCaptions(_ ids: Set<UUID>) -> Bool {
        let targets = project.captionTargets(ids)
        return project.clips.contains { targets.contains($0.id) && $0.captioned == true }
    }

    /// Picks captions on the caption track (clips are let go).
    func selectCaptions(_ ids: Set<String>) {
        if !selection.isEmpty { selection = [] }
        captionSelection = ids
        captionsFocused = false
    }

    /// Clicking elsewhere on the timeline lets go of captions.
    func releaseCaptions() {
        if !captionSelection.isEmpty { captionSelection = [] }
        if captionsFocused { captionsFocused = false }
    }

    /// The caption track's header: shows the caption style in the inspector.
    func focusCaptions() {
        if !selection.isEmpty { selection = [] }
        captionSelection = []
        captionsFocused = true
    }

    /// Leaves the picked captions' words out (the speech isn't touched).
    func deleteSelectedCaptions() {
        let picked = captionBlocks.filter { captionSelection.contains($0.id) }
        guard !picked.isEmpty else { return }
        captionSelection = []
        mutate { p in for b in picked { p.setCaptionText(b, to: "") } }
    }

    func setCaptionText(_ block: CaptionBlock, to text: String) {
        mutate { $0.setCaptionText(block, to: text) }
    }

    /// A caption's words as they're typed, shown at once; one undo step when typing ends (commitLive),
    /// or put back with discardLive. Empty text waits for more typing rather than removing the caption.
    func typeCaptionText(_ block: CaptionBlock, _ text: String) {
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        live(autoCommit: false) { $0.setCaptionText(block, to: text) }
    }

    func setCaptionsHidden(_ hidden: Bool) {
        mutate { $0.captions?.hidden = hidden }
    }

    /// Style changes; `live` for a slider being dragged.
    /// `settles`: a live change that becomes an undo step by itself once it stops (colour wells).
    func setCaptionStyle(live: Bool = false, settles: Bool = false, _ change: (inout CaptionStyle) -> Void) {
        guard project.captions != nil else { return }
        if live {
            self.live(autoCommit: settles) { p in if p.captions != nil { change(&p.captions!.style) } }
        } else {
            mutate { p in if p.captions != nil { change(&p.captions!.style) } }
        }
    }

    // MARK: Freeze frame

    /// Holds the frame under the playhead for two seconds: the clip splits there, a freeze frame goes
    /// in, and everything after it on the clip's tracks moves along to make room.
    /// The picked video clip under the playhead, which Freeze Frame holds.
    var freezeTarget: Clip? {
        let t = project.snapFrame(playhead)
        return project.clips.first { selection.contains($0.id) && $0.kind == .video && !$0.isFreeze && !project.isLocked($0.trackID) && t >= $0.start && t < $0.end }
    }

    func freezeFrame(seconds hold: Double = 2) {
        let t = project.snapFrame(playhead)
        guard let c = freezeTarget else { return }
        var source = c.sourceTime(at: t)
        if c.playsBackwards, let length = project.asset(c.assetID)?.duration { source = max(0, length - source - 0.001) }
        var made: UUID?
        mutate { p in
            let group = p.linked([c.id])
            _ = p.split(ids: group, at: t)
            let tracks = Set(p.clips.filter { group.contains($0.id) }.map(\.trackID))
            var shifting = Set(p.clips.filter { tracks.contains($0.trackID) && $0.start >= t - 1e-6 }.map(\.id))
            shifting = p.unlocked(p.linked(shifting))
            for i in p.clips.indices where shifting.contains(p.clips[i].id) { p.clips[i].start += hold }
            var f = Clip(trackID: c.trackID, kind: .video, assetID: c.assetID, start: t, duration: hold, sourceStart: source)
            f.freeze = true
            f.grade = c.grade
            f.transform = c.transform
            p.clips.append(f)
            p.resolveOverlaps(keeping: shifting.union([f.id]))
            made = f.id
        }
        if let made { selection = [made] }
    }

    // MARK: Reverse

    /// Plays the selected clip (and its linked audio) backwards, straight away and at any length:
    /// the picture is read backwards from the original file as it plays, and the sound is reversed
    /// once per file in the background (a fraction of a second for most). Reversing again plays
    /// it forwards.
    func reverseSelection() {
        guard let c = project.clips.first(where: { selection.contains($0.id) && $0.playsSource && !project.isLocked($0.trackID) }) else { return }
        let group = project.unlocked(project.linked([c.id]))

        // Older projects reversed into a copy of the file: point back at the original footage.
        if c.reversedFrom != nil {
            mutate { p in
                for i in p.clips.indices where group.contains(p.clips[i].id) {
                    guard let from = p.clips[i].reversedFrom else { continue }
                    p.clips[i].assetID = from.assetID
                    p.clips[i].sourceStart = from.sourceStart
                    p.clips[i].reversedFrom = nil
                }
            }
            return
        }

        let backwards = !c.playsBackwards
        for m in project.clips where group.contains(m.id) && m.kind == .audio && backwards {
            if let id = m.assetID { media.prepareReversedAudio(id) }
        }
        mutate { p in
            for i in p.clips.indices where group.contains(p.clips[i].id) && p.clips[i].playsSource && p.clips[i].reversedFrom == nil {
                guard let length = p.asset(p.clips[i].assetID)?.duration else { continue }
                let m = p.clips[i]
                // The same stretch of the file, measured from the other end.
                p.clips[i].sourceStart = max(0, length - (m.sourceStart + m.sourceLength))
                p.clips[i].ramp = m.ramp?.mirrored(length: length)
                p.clips[i].reversed = backwards ? true : nil
            }
        }
    }

    // MARK: Gaps

    func deleteGap(on track: UUID, at t: Double) {
        guard let g = project.gap(on: track, at: t) else { return }
        mutate { $0.pullLeft(on: track, from: g.end, by: g.end - g.start) }
    }

    /// Closes the gaps on the selected clips' tracks, or on every track with nothing selected.
    func closeAllGaps(on tracks: [UUID]? = nil) {
        let chosen = tracks ?? {
            let selected = Set(project.clips.filter { selection.contains($0.id) }.map(\.trackID))
            return selected.isEmpty ? (project.videoTracks + project.audioTracks).map(\.id) : Array(selected)
        }()
        mutate { p in for t in chosen { p.closeAllGaps(on: t) } }
    }

}
