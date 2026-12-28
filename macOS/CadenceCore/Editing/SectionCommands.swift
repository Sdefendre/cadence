//
//  SectionCommands.swift
//  CadenceCore
//

import Foundation

// Logic's section edits between the locators: they work on a stretch of time across every
// track at once, so a song can be shortened, opened up or extended. They share their work
// with the arrangement-marker edits (see TimelineEdits.swift).

/// Removes everything between two positions and closes the gap: what came after moves back.
public struct CutSection: EditCommand {
  public var range: Range<Tick>

  public init(_ range: Range<Tick>) {
    self.range = range
  }

  public var actionName: String { "Cut Section" }

  public func apply(to project: inout Project) throws {
    try project.requireSectionRange(range)
    try project.removeTime(range)
    let length = range.upperBound - range.lowerBound
    project.arrangement = project.arrangement.compactMap { section in
      // Sections lose the part that was cut, and later ones move back.
      let start = section.start >= range.upperBound ? section.start - length : min(section.start, range.lowerBound)
      let end = section.end >= range.upperBound ? section.end - length : min(section.end, range.lowerBound)
      guard end > start else { return nil }
      var moved = section
      moved.start = start
      moved.length = end - start
      return moved
    }
  }
}

/// Opens up empty time between two positions: what came after the first moves later.
public struct InsertSilence: EditCommand {
  public var range: Range<Tick>

  public init(_ range: Range<Tick>) {
    self.range = range
  }

  public var actionName: String { "Insert Silence" }

  public func apply(to project: inout Project) throws {
    try project.requireSectionRange(range)
    let length = range.upperBound - range.lowerBound
    try project.insertTime(at: range.lowerBound, length: length)
    for index in project.arrangement.indices {
      if project.arrangement[index].start >= range.lowerBound {
        project.arrangement[index].start = project.arrangement[index].start + length
      } else if project.arrangement[index].end > range.lowerBound {
        // A section the silence falls inside grows by it.
        project.arrangement[index].length = project.arrangement[index].length + length
      }
    }
  }
}

/// Repeats everything between two positions straight after them, `times` times; what came
/// after moves later to make room.
public struct RepeatSection: EditCommand {
  public var range: Range<Tick>
  public var times: Int

  public init(_ range: Range<Tick>, times: Int = 1) {
    self.range = range
    self.times = max(1, times)
  }

  public var actionName: String { "Repeat Section" }

  public func apply(to project: inout Project) throws {
    try project.requireSectionRange(range)
    try project.repeatTime(range, times: times)
    let added = (range.upperBound - range.lowerBound) * Int64(times)
    for index in project.arrangement.indices where project.arrangement[index].start >= range.upperBound {
      project.arrangement[index].start = project.arrangement[index].start + added
    }
  }
}

extension Project {
  func requireSectionRange(_ range: Range<Tick>) throws {
    guard range.lowerBound >= .zero, !range.isEmpty else {
      throw EditError.invalidValue("Set the locators (the cycle range) around the section first.")
    }
  }

  /// Splits every region that crosses `position` there, so section edits cut cleanly.
  mutating func splitRegions(at position: Tick) throws {
    splitLoops(at: position)
    let crossing = tracks.flatMap(\.regions).filter { $0.start < position && position < $0.end }
    for region in crossing {
      do {
        try SplitRegion(region.id, at: position).apply(to: &self)
      } catch {
        throw EditError.invalidValue(
          "“\(region.name)” crosses the edge of the section and can't be split there: \(error.localizedDescription)")
      }
    }
  }

  /// Divides looped regions playing at `position`, so what's after it can move by itself:
  /// the loop stops there and a copy carries on from there. A repeat that `position` falls
  /// inside becomes a region of its own (for `splitRegions` to cut), with the whole loop
  /// carrying on after it. The loops get ends, so they don't run on into time that opens up.
  private mutating func splitLoops(at position: Tick) {
    for trackIndex in tracks.indices {
      var ends = playedEnds(ofTrackAt: trackIndex)
      for region in tracks[trackIndex].regions where region.isLooped && region.start < position {
        guard let end = ends[region.id], end >= position,
          let index = tracks[trackIndex].regions.firstIndex(where: { $0.id == region.id })
        else { continue }
        /// The region repeating from `start` to `end`.
        func loop(from start: Tick, to end: Tick) -> Region {
          var loop = region
          loop.start = start
          loop.length = min(region.length, end - start)
          loop.isLooped = end > loop.end
          loop.loopedLength = loop.isLooped ? end - start : nil
          return loop
        }
        let repeats = (position - region.start).rawValue / region.length.rawValue
        let repeatStart = region.start + region.length * repeats
        var pieces: [Region]
        if end == position {
          pieces = [loop(from: region.start, to: end)]
        } else if repeatStart == position {
          pieces = [loop(from: region.start, to: position), loop(from: position, to: end)]
        } else {
          let repeatEnd = min(repeatStart + region.length, end)
          pieces = [loop(from: repeatStart, to: repeatEnd)]
          if repeatStart > region.start { pieces.insert(loop(from: region.start, to: repeatStart), at: 0) }
          if repeatEnd < end { pieces.append(loop(from: repeatEnd, to: end)) }
        }
        for piece in pieces.indices.dropFirst() { pieces[piece].id = UUID() }
        for piece in pieces { ends[piece.id] = piece.loopEnd ?? piece.end }
        tracks[trackIndex].regions.replaceSubrange(index...index, with: pieces)
      }
      tracks[trackIndex].sortRegions()
      writeOutLoops(onTrackAt: trackIndex, stoppingBefore: ends)
    }
  }

  /// Makes each repeat a region of its own in the loops that stop before their `ends`. Loops
  /// stop at the next region, so where they overlap, a piece of one can cut another short.
  private mutating func writeOutLoops(onTrackAt trackIndex: Int, stoppingBefore ends: [Region.ID: Tick]) {
    while true {
      let played = playedEnds(ofTrackAt: trackIndex)
      // The repeats can cut other loops short in turn, so look again after each.
      guard
        let index = tracks[trackIndex].regions.firstIndex(where: { region in
          guard region.isLooped, let end = ends[region.id], let stop = played[region.id] else { return false }
          return stop < end
        }), let end = ends[tracks[trackIndex].regions[index].id]
      else { return }
      var region = tracks[trackIndex].regions[index]
      region.isLooped = false
      region.loopedLength = nil
      tracks[trackIndex].regions[index] = region
      while region.end < end {
        region.id = UUID()
        region.start = region.end
        region.length = min(region.length, end - region.start)
        tracks[trackIndex].regions.append(region)
      }
      tracks[trackIndex].sortRegions()
    }
  }

  /// Where each region of a track stops playing, its repeats included.
  private func playedEnds(ofTrackAt trackIndex: Int) -> [Region.ID: Tick] {
    Dictionary(tracks[trackIndex].playedRegions(until: endPosition).map { ($0.id, $0.end) }, uniquingKeysWith: max)
  }
}
