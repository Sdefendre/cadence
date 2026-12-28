//
//  DAWProjectTests.swift
//  CadenceCoreTests
//

import Compression
import Foundation
import Testing
@testable import CadenceCore

/// DAWproject interchange: the ZIP container, a song exported and read back, and a project
/// written the way other apps write them.
struct DAWProjectTests {
  private let beat = Tick(960)

  // MARK: ZIP

  @Test func zipArchivesRoundTripAndReadDeflatedEntries() throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "zip-\(UUID().uuidString).zip")
    defer { try? FileManager.default.removeItem(at: url) }
    let entries = [
      ZipArchive.Entry(path: "project.xml", data: Data("<Project/>".utf8)),
      ZipArchive.Entry(path: "audio/ü.wav", data: Data((0..<5000).map { UInt8($0 % 251) })),
    ]
    try ZipArchive.write(entries, to: url)
    let read = try ZipArchive.read(Data(contentsOf: url))
    #expect(read.map(\.path) == entries.map(\.path))
    #expect(read.map(\.data) == entries.map(\.data))
    // The checksum is the standard CRC-32.
    #expect(ZipArchive.crc32(Data("123456789".utf8)) == 0xCBF4_3926)

    // Deflated, as most apps write: inflated back to the original.
    let text = Data(String(repeating: "Cadence DAWproject ", count: 200).utf8)
    var compressed = Data(count: text.count + 64)
    let size = compressed.withUnsafeMutableBytes { destination in
      text.withUnsafeBytes { source in
        compression_encode_buffer(
          destination.bindMemory(to: UInt8.self).baseAddress!, text.count + 64, source.bindMemory(to: UInt8.self).baseAddress!,
          text.count, nil, COMPRESSION_ZLIB)
      }
    }
    #expect(try ZipArchive.inflate(compressed.prefix(size), size: text.count, name: "x") == text)
    #expect(throws: ZipArchive.ZipError.self) { try ZipArchive.read(Data("not a zip at all, sorry".utf8)) }
  }

  /// Damaged archives are refused; none may crash the app.
  @Test func damagedArchivesAreRefused() throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "zip-\(UUID().uuidString).zip")
    defer { try? FileManager.default.removeItem(at: url) }
    try ZipArchive.write([ZipArchive.Entry(path: "project.xml", data: Data("<Project/>".utf8))], to: url)
    let archive = [UInt8](try Data(contentsOf: url))
    let directory = Int(archive.le32(at: archive.count - 22 + 16))

    // A name said to run past the end of the file.
    var longName = archive
    longName.replaceSubrange((directory + 28)..<(directory + 30), with: [0xFF, 0xFF])
    #expect(throws: ZipArchive.ZipError.self) { try ZipArchive.read(Data(longName)) }

    // A deflated entry said to be 4 GB, and one with no data at all.
    var huge = archive
    huge[directory + 10] = 8
    huge.replaceSubrange((directory + 24)..<(directory + 28), with: [0xFF, 0xFF, 0xFF, 0xFF])
    #expect(throws: ZipArchive.ZipError.self) { try ZipArchive.read(Data(huge)) }
    #expect(throws: ZipArchive.ZipError.self) { try ZipArchive.inflate(Data(), size: 10, name: "x") }

    // Any one byte changed: an error or some entries, never a crash.
    for index in archive.indices {
      for value: UInt8 in [0x00, 0x7F, 0xFF] {
        var damaged = archive
        damaged[index] = value
        _ = try? ZipArchive.read(Data(damaged))
      }
    }
  }

  // MARK: Round trip

  private func song() -> Project {
    var project = Project()
    try? project.tempoMap.setTempo(96)
    try? project.tempoMap.setTempo(120, at: beat * 16)
    project.tempoMap.setRamp(true, at: beat * 16)
    try? project.tempoMap.setTempo(110, at: beat * 32)
    try? project.tempoMap.setTimeSignature(TimeSignature(beatsPerBar: 3, beatUnit: 4), atBarIndex: 4)
    project.markers = [Marker(name: "Bridge", position: beat * 8)]
    project.masterVolume = -3

    let reverb = Track(name: "Reverb", kind: .aux)
    var keys = Track(name: "Keys", kind: .softwareInstrument, color: .purple)
    keys.channel.instrument = .audioUnit(CadenceInstrument.retroSynth.makeReference())
    keys.channel.volume = -6
    keys.channel.pan = -0.5
    keys.channel.isMuted = true
    keys.channel.sends = [Send(destinationTrackID: reverb.id, level: -12)]
    var compressor = BuiltInEffect.compressor.makeReference()
    compressor.state = Data("state".utf8)
    compressor.isBypassed = true
    keys.channel.inserts = [compressor]
    let notes = [MIDINote(pitch: 60, velocity: 100, start: .zero, length: beat), MIDINote(pitch: 67, velocity: 64, start: beat, length: beat * 2)]
    var looped = Region(name: "Riff", start: beat * 4, length: beat * 4, content: .midi(MIDISequence(notes: notes)))
    looped.isLooped = true
    looped.loopedLength = beat * 12
    keys.regions = [looped]
    keys.automation = [AutomationLane(parameter: .volume, points: [AutomationPoint(position: .zero, value: -6), AutomationPoint(position: beat * 8, value: 0)])]

    let file = AudioFileReference(fileName: "Vox.wav", sampleRate: 48_000, channelCount: 1, frameCount: 96_000)
    project.audioFiles = [file]
    var vocals = Track(name: "Vocals", kind: .audio)
    vocals.regions = [Region(name: "Take 1", start: beat * 2, length: beat * 2, content: .audio(AudioRegionContent(fileID: file.id, fileStartFrame: 24_000, fadeIn: 0.1)))]

    var stack = Track(name: "Band", kind: .aux)
    stack.isSummingStack = true
    var bass = Track(name: "Bass", kind: .softwareInstrument)
    bass.channel.instrument = .generalMIDI(program: 33)
    bass.stackID = stack.id
    project.tracks = [keys, vocals, stack, bass, reverb]
    return project
  }

  private func roundTrip(_ project: Project) throws -> (DAWProject.Import, DAWProject.Export) {
    let export = DAWProject.export(project, title: "Demo", audioData: { _ in Data(repeating: 1, count: 100) }, pluginState: { $0.state })
    let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).dawproject")
    defer { try? FileManager.default.removeItem(at: url) }
    try ZipArchive.write(export.entries, to: url)
    return (try DAWProject.read(ZipArchive.read(Data(contentsOf: url))), export)
  }

  @Test func aSongComesBackAsItWent() throws {
    let original = song()
    let (imported, export) = try roundTrip(original)
    let project = imported.project
    #expect(imported.title == "Demo")
    #expect(export.warnings.contains { $0.contains("General MIDI") }, "The GM bass is named as not carrying over")

    // Tempo, ramps, meters, markers.
    #expect(project.tempoMap.tempoChanges.map(\.bpm) == [96, 120, 110])
    #expect(project.tempoMap.tempoChanges.map(\.rampsToNext) == [false, true, false])
    #expect(project.tempoMap.timeSignature(atBarIndex: 4) == TimeSignature(beatsPerBar: 3, beatUnit: 4))
    #expect(project.markers.map(\.name) == ["Bridge"])
    #expect(abs(project.masterVolume - -3) < 0.01)

    // Tracks, in order, with their kinds and the stack.
    #expect(project.tracks.map(\.name) == ["Keys", "Vocals", "Band", "Bass", "Reverb"])
    #expect(project.tracks.map(\.kind) == [.softwareInstrument, .audio, .aux, .softwareInstrument, .aux])
    let stack = try #require(project.tracks.first { $0.name == "Band" })
    #expect(stack.isSummingStack)
    #expect(project.tracks.first { $0.name == "Bass" }?.stackID == stack.id)

    // The mixer.
    let keys = try #require(project.tracks.first { $0.name == "Keys" })
    #expect(abs(keys.channel.volume - -6) < 0.01 && abs(keys.channel.pan - -0.5) < 0.001 && keys.channel.isMuted)
    #expect(keys.color == .purple)
    let reverb = try #require(project.tracks.first { $0.name == "Reverb" })
    #expect(keys.channel.sends.first?.destinationTrackID == reverb.id)
    #expect(abs((keys.channel.sends.first?.level ?? 0) - -12) < 0.01)
    if case .audioUnit(let synth) = keys.channel.instrument {
      #expect(synth.componentSubType == CadenceInstrument.retroSynth.subType)
    } else {
      Issue.record("The Retro Synth is the instrument again")
    }
    #expect(keys.channel.inserts.first?.state == Data("state".utf8))
    #expect(keys.channel.inserts.first?.isBypassed == true)

    // Regions and notes.
    let riff = try #require(keys.regions.first)
    #expect(riff.start == beat * 4 && riff.length == beat * 4 && riff.isLooped && riff.loopedLength == beat * 12)
    guard case .midi(let sequence) = riff.content else { Issue.record("MIDI"); return }
    #expect(sequence.notes.map(\.pitch) == [60, 67])
    #expect(sequence.notes.map(\.velocity) == [100, 64])
    #expect(sequence.notes.map(\.length) == [beat, beat * 2])

    // Audio, with its offset and fade, and a file to copy in.
    let take = try #require(project.tracks.first { $0.name == "Vocals" }?.regions.first)
    guard case .audio(let content) = take.content else { Issue.record("audio"); return }
    #expect(content.fileStartFrame == 24_000 && abs(content.fadeIn - 0.1) < 0.0001)
    #expect(imported.audioFiles.count == 1 && imported.audioFiles[0].reference.id == content.fileID)

    // Automation.
    #expect(keys.automation.first?.points.map(\.position) == [.zero, beat * 8])
    #expect(abs((keys.automation.first?.points.first?.value ?? 0) - -6) < 0.01)
  }

  // MARK: Other apps' files

  @Test func projectsFromOtherAppsAreRead() throws {
    let xml = """
      <?xml version="1.0" encoding="UTF-8"?>
      <Project version="1.0">
        <Application name="Other DAW" version="5.0"/>
        <Transport><Tempo unit="bpm" value="140.0" id="t"/><TimeSignature numerator="6" denominator="8"/></Transport>
        <Structure>
          <Track contentType="tracks" id="g" name="Drums Group" color="#ff0000">
            <Channel role="submix" id="gc" destination="m"><Volume unit="linear" value="1.0" id="gv"/></Channel>
            <Track contentType="audio" id="k" name="Kick">
              <Channel role="regular" id="kc" destination="gc">
                <Devices><Vst3Plugin deviceName="Pro-Q 3" name="Pro-Q 3" deviceRole="audioFX"/></Devices>
                <Volume unit="linear" value="0.5" id="kv"/><Pan unit="normalized" value="0.75" id="kp"/>
              </Channel>
            </Track>
          </Track>
          <Track contentType="notes" id="s" name="Lead"><Channel role="regular" id="sc" destination="m"/></Track>
          <Track contentType="audio notes" id="mt" name="Master"><Channel role="master" id="m"><Volume unit="linear" value="0.5" id="mv"/></Channel></Track>
        </Structure>
        <Arrangement>
          <Lanes timeUnit="beats">
            <Lanes track="s">
              <Clips><Clip time="4.0" duration="4.0" playStart="0.0"><Notes><Note time="0.5" duration="0.5" key="72" vel="0.5"/></Notes></Clip></Clips>
            </Lanes>
            <Lanes track="k">
              <Clips><Clip time="0.0" duration="2.0" contentTimeUnit="beats" playStart="0.0">
                <Warps timeUnit="beats" contentTimeUnit="seconds">
                  <Audio sampleRate="44100" channels="2" duration="1.0"><File path="audio/kick.wav"/></Audio>
                  <Warp time="0.0" contentTime="0.0"/><Warp time="2.0" contentTime="1.0"/>
                </Warps>
              </Clip></Clips>
              <Points unit="linear"><Target parameter="kv"/><RealPoint time="0.0" value="1.0"/><RealPoint time="2.0" value="0.0"/></Points>
            </Lanes>
          </Lanes>
        </Arrangement>
      </Project>
      """
    let imported = try DAWProject.read([
      ZipArchive.Entry(path: "project.xml", data: Data(xml.utf8)), ZipArchive.Entry(path: "audio/kick.wav", data: Data([1, 2, 3])),
    ])
    let project = imported.project
    #expect(project.tempoMap.tempoChanges.first?.bpm == 140)
    #expect(project.tempoMap.timeSignature(atBarIndex: 0) == TimeSignature(beatsPerBar: 6, beatUnit: 8))
    #expect(project.tracks.map(\.name) == ["Drums Group", "Kick", "Lead"])
    #expect(project.tracks[0].isSummingStack && project.tracks[1].stackID == project.tracks[0].id)
    #expect(project.tracks[0].color == .red)
    #expect(abs(project.tracks[1].channel.volume - -6.02) < 0.01 && abs(project.tracks[1].channel.pan - 0.5) < 0.001)
    #expect(abs(project.masterVolume - -6.02) < 0.01)
    #expect(project.tracks[1].channel.output == .stereoOut, "Its group already gathers it")
    #expect(project.tracks[2].regions.first?.start == beat * 4)
    guard case .midi(let sequence) = project.tracks[2].regions.first?.content else { Issue.record("notes"); return }
    #expect(sequence.notes.first?.start == Tick(480) && sequence.notes.first?.velocity == 64)
    #expect(project.tracks[1].regions.count == 1 && imported.audioFiles.first?.data == Data([1, 2, 3]))
    #expect(project.tracks[1].automation.first?.points.count == 2)
    // What didn't carry over is said.
    #expect(imported.warnings.contains { $0.contains("Pro-Q 3") && $0.contains("Vst3") })
    #expect(imported.warnings.contains { $0.contains("warped") })
  }

  @Test func loopedAudioStaysLooped() throws {
    var project = Project()
    try project.tempoMap.setTempo(120)
    let file = AudioFileReference(fileName: "Beat.wav", sampleRate: 48_000, channelCount: 1, frameCount: 96_000)
    project.audioFiles = [file]
    var looped = Region(name: "Beat", start: beat * 4, length: beat * 4, content: .audio(AudioRegionContent(fileID: file.id)))
    looped.isLooped = true
    looped.loopedLength = beat * 16
    let once = Region(name: "Once", start: beat * 24, length: beat * 4, content: .audio(AudioRegionContent(fileID: file.id)))
    project.tracks = [Track(name: "Drums", kind: .audio, regions: [looped, once])]
    let export = DAWProject.export(project, title: "Loop", audioData: { _ in Data([1]) }, pluginState: { _ in nil })
    let regions = try DAWProject.read(export.entries).project.tracks[0].regions
    #expect(regions.map(\.isLooped) == [true, false])
    #expect(regions.map(\.length) == [beat * 4, beat * 4])
    #expect(regions[0].loopedLength == beat * 16)
  }

  /// The Loop switch sets no loop end: the region repeats to the next one, or the song's end.
  @Test func loopsWithoutAnEndAreExportedAsFarAsTheyPlay() throws {
    let notes = MIDISequence(notes: [MIDINote(pitch: 60, start: .zero, length: beat)])
    func riff(at start: Tick, loopedLength: Tick? = nil) -> Region {
      Region(name: "Riff", start: start, length: beat * 4, content: .midi(notes), isLooped: true, loopedLength: loopedLength)
    }
    let fill = Region(name: "Fill", start: beat * 16, length: beat * 4, content: .midi(notes))
    var project = Project(tracks: [
      Track(name: "To the fill", kind: .softwareInstrument, regions: [riff(at: .zero), fill, riff(at: beat * 20)]),
      Track(name: "Stopped by the fill", kind: .softwareInstrument, regions: [riff(at: .zero, loopedLength: beat * 24), fill]),
      Track(name: "No room", kind: .softwareInstrument, regions: [riff(at: beat * 12), fill]),
    ])
    project.endPosition = beat * 32
    let imported = try DAWProject.read(DAWProject.export(project, title: "Loop", audioData: { _ in nil }, pluginState: { _ in nil }).entries).project
    #expect(imported.tracks[0].regions.map(\.loopedLength) == [beat * 16, nil, beat * 12])
    #expect(imported.tracks[1].regions.map(\.loopedLength) == [beat * 16, nil])
    #expect(imported.tracks[2].regions.map(\.isLooped) == [false, false])
    for (track, original) in zip(imported.tracks, project.tracks) {
      #expect(track.playedRegions(until: project.endPosition).map(\.start) == original.playedRegions(until: project.endPosition).map(\.start))
    }
  }

  @Test func takeFoldersAreExportedAsTheirCompPlays() throws {
    var project = Project()
    try project.tempoMap.setTempo(120)
    let files = ["One.wav", "Two.wav"].map { AudioFileReference(fileName: $0, sampleRate: 48_000, channelCount: 1, frameCount: 192_000) }
    project.audioFiles = files
    let takes = files.map { Take(name: $0.fileName, content: .audio(AudioRegionContent(fileID: $0.id))) }
    let comp = [
      CompSection(start: .zero, end: beat * 2, takeID: takes[0].id), CompSection(start: beat * 2, end: beat * 8, takeID: takes[1].id),
    ]
    let folder = Region(
      name: "Vocal", start: beat * 4, length: beat * 8, content: takes[0].content, takeFolder: TakeFolder(takes: takes, comp: comp))
    project.tracks = [Track(name: "Vocals", kind: .audio, regions: [folder])]
    let export = DAWProject.export(project, title: "Comp", audioData: { _ in Data([1]) }, pluginState: { _ in nil })
    let imported = try DAWProject.read(export.entries).project
    let regions = imported.tracks[0].regions
    #expect(regions.map(\.start) == [beat * 4, beat * 6])
    #expect(regions.map(\.length) == [beat * 2, beat * 6])
    let played = regions.compactMap { region -> (name: String?, frame: Int64)? in
      guard case .audio(let content) = region.content else { return nil }
      return (imported.audioFile(withID: content.fileID)?.fileName, content.fileStartFrame)
    }
    #expect(played.map(\.name) == ["One.wav", "Two.wav"], "Each part plays the take chosen for it")
    #expect(played.map(\.frame) == [0, 48_000])
  }

  /// A clip can start playing somewhere other than its loop's start: it plays on to the loop's
  /// end, then repeats the loop. Here one beat is half a second.
  @Test(arguments: [
    // playStart, loopStart, loopEnd (beats), duration; the content beat heard at each beat of the clip.
    (0.0, 2.0, 6.0, 16.0, [0.0, 1, 2, 3, 4, 5, 2, 3, 4, 5, 2, 3, 4, 5, 2, 3]),
    (3.0, 2.0, 6.0, 9.0, [3.0, 4, 5, 2, 3, 4, 5, 2, 3]),
    (3.0, 2.0, 6.0, 4.0, [3.0, 4, 5, 2]),
    (0.0, 2.0, 6.0, 5.0, [0.0, 1, 2, 3, 4]),
    (7.0, 2.0, 6.0, 3.0, [7.0, 8, 9]),
  ])
  func loopsRepeatFromTheirOwnStart(playStart: Double, loopStart: Double, loopEnd: Double, duration: Double, heard: [Double]) throws {
    let notes = (0..<12).map { "<Note time=\"\($0).0\" duration=\"0.5\" key=\"\(60 + $0)\"/>" }.joined()
    func clip(_ scale: Double, _ unit: String, _ content: String) -> String {
      """
      <Clips><Clip time="4.0" duration="\(duration)" contentTimeUnit="\(unit)" playStart="\(playStart * scale)" \
      loopStart="\(loopStart * scale)" loopEnd="\(loopEnd * scale)" fadeTimeUnit="seconds" fadeInTime="0.1" fadeOutTime="0.2">\(content)</Clip></Clips>
      """
    }
    let audio = "<Audio sampleRate=\"48000\" channels=\"1\" duration=\"6.0\"><File path=\"a.wav\"/></Audio>"
    let xml = """
      <Project version="1.0">
        <Transport><Tempo value="120" id="t"/></Transport>
        <Structure>
          <Track contentType="notes" id="n" name="Notes"/><Track contentType="audio" id="s" name="Seconds"/>
          <Track contentType="audio" id="b" name="Beats"/>
        </Structure>
        <Arrangement><Lanes timeUnit="beats">
          <Lanes track="n">\(clip(1, "beats", "<Notes>\(notes)</Notes>"))</Lanes>
          <Lanes track="s">\(clip(0.5, "seconds", audio))</Lanes>
          <Lanes track="b">\(clip(1, "beats", audio))</Lanes>
        </Lanes></Arrangement>
      </Project>
      """
    let imported = try DAWProject.read([
      ZipArchive.Entry(path: "project.xml", data: Data(xml.utf8)), ZipArchive.Entry(path: "a.wav", data: Data([1])),
    ])
    let project = imported.project, warnings = imported.warnings
    try #require(project.tracks.count == 3)
    for track in project.tracks {
      let played = track.playedRegions(until: beat * 100)
      #expect(played.last?.end == beat * 4 + DAWProject.tick(beats: duration), "\(track.name)")
      let beats = (0..<heard.count).map { index -> Double? in
        let position = DAWProject.tick(beats: Double(4 + index))
        guard let region = played.first(where: { $0.start <= position && position < $0.end }) else { return nil }
        switch region.content {
        case .audio(let audio):
          return Double(audio.fileStartFrame) / 24_000 + Double((position - region.start).rawValue) / DAWProject.ticksPerBeat
        case .midi(let sequence):
          let note = sequence.notes.first(where: { region.start + $0.start == position })
          return note.map { Double($0.pitch) - 60 }
        }
      }
      #expect(beats == heard, "\(track.name)")
      // Joins inside the clip have no fades; a fade out the loop can't hold is reported.
      let fades = played.compactMap { region -> AudioRegionContent? in
        if case .audio(let audio) = region.content { audio } else { nil }
      }
      if !fades.isEmpty {
        #expect(fades.map { $0.fadeIn > 0 } == fades.indices.map { $0 == 0 }, "\(track.name)")
        #expect(fades.dropLast().allSatisfy { $0.fadeOut == 0 }, "\(track.name)")
        #expect((fades.last?.fadeOut == 0) == warnings.contains { $0.contains("fade out") }, "\(track.name)")
      }
    }
  }

  /// A split clip's fades stay within its first and last regions, so the volume never jumps
  /// where they meet; the import says when that shortens one. The clip plays 1.5 s, then 0.5 s.
  @Test(arguments: [
    // The clip's fades in seconds, then what each end keeps.
    (0.1, 0.2, 0.1, 0.2), (0.1, 1.0, 0.1, 0.5), (1.8, 0.2, 1.5, 0.2),
  ])
  func splitClipsFadeWithoutJumps(fadeIn: Double, fadeOut: Double, keptIn: Double, keptOut: Double) throws {
    let xml = """
      <Project version="1.0">
        <Transport><Tempo value="120" id="t"/></Transport>
        <Structure><Track contentType="audio" id="a" name="Audio"/></Structure>
        <Arrangement><Lanes timeUnit="beats"><Lanes track="a"><Clips>
          <Clip time="4.0" duration="4.0" contentTimeUnit="beats" playStart="3.0" loopStart="2.0" loopEnd="6.0" \
      fadeTimeUnit="seconds" fadeInTime="\(fadeIn)" fadeOutTime="\(fadeOut)">
            <Audio sampleRate="48000" channels="1" duration="6.0"><File path="a.wav"/></Audio>
          </Clip>
        </Clips></Lanes></Lanes></Arrangement>
      </Project>
      """
    let imported = try DAWProject.read([
      ZipArchive.Entry(path: "project.xml", data: Data(xml.utf8)), ZipArchive.Entry(path: "a.wav", data: Data([1])),
    ])
    let contents = imported.project.tracks[0].regions.compactMap { region -> AudioRegionContent? in
      if case .audio(let audio) = region.content { audio } else { nil }
    }
    try #require(contents.count == 2)
    #expect(abs(contents[0].fadeIn - keptIn) < 0.001 && contents[0].fadeOut == 0)
    #expect(contents[1].fadeIn == 0 && abs(contents[1].fadeOut - keptOut) < 0.001)
    #expect(imported.warnings.contains { $0.contains("shortened") } == (fadeIn != keptIn || fadeOut != keptOut))
  }

  /// Numbers no song has are skipped, not turned into positions (which would crash).
  @Test(arguments: ["nan", "inf", "-inf", "1e300"])
  func impossibleNumbersAreSkipped(number: String) throws {
    let xml = """
      <Project version="1.0">
        <Transport><Tempo value="\(number)" id="t"/></Transport>
        <Structure>
          <Track contentType="notes" id="s" name="Lead"><Channel role="regular" id="sc"><Volume value="\(number)" id="v"/></Channel></Track>
          <Track contentType="audio" id="a" name="Audio"/>
        </Structure>
        <Arrangement>
          <Markers><Marker time="\(number)" name="M"/></Markers>
          <Lanes timeUnit="beats">
            <Lanes track="s"><Clips>
              <Clip time="\(number)" duration="4.0"><Notes/></Clip>
              <Clip time="0.0" duration="4.0"><Notes>
                <Note time="0.0" duration="1.0" key="60" vel="\(number)"/><Note time="\(number)" duration="1.0" key="60"/>
              </Notes></Clip>
            </Clips></Lanes>
            <Lanes track="a"><Clips>
              <Clip time="0.0" duration="4.0"><Audio sampleRate="\(number)" duration="\(number)"><File path="a.wav"/></Audio></Clip>
            </Clips></Lanes>
          </Lanes>
        </Arrangement>
      </Project>
      """
    let project = try DAWProject.read([
      ZipArchive.Entry(path: "project.xml", data: Data(xml.utf8)), ZipArchive.Entry(path: "a.wav", data: Data([1])),
    ]).project
    #expect(project.markers.isEmpty)
    #expect(project.tracks[0].regions.count == 1)
    guard case .midi(let sequence) = project.tracks[0].regions.first?.content else { Issue.record("notes"); return }
    #expect(sequence.notes.count == 1)
    #expect(project.tracks[1].regions.count == 1)
  }

  @Test func archivesWithoutAProjectAreRefused() {
    #expect(throws: DAWProject.ImportError.self) { try DAWProject.read([ZipArchive.Entry(path: "readme.txt", data: Data())]) }
  }
}
