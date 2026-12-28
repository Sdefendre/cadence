//
//  PackageSavingTests.swift
//  CadenceTests
//

import AVFAudio
import Foundation
import CadenceCore
@testable import Cadence
import Testing

/// Saving a song keeps its audio and backups, save after save, as the document system does
/// it: writing the package atomically, and handing each save the package read or last written.
@MainActor
struct PackageSavingTests {
  private let folder = FileManager.default.temporaryDirectory.appending(path: "PackageSavingTests-\(UUID().uuidString)")

  init() throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  private func stagedFile(_ name: String) throws -> URL {
    let url = folder.appending(path: name)
    try Data(repeating: 7, count: 4096).write(to: url)
    return url
  }

  private func audioNames(in package: URL) -> Set<String> {
    Set((try? FileManager.default.contentsOfDirectory(atPath: package.appending(path: ProjectArchive.audioFilesDirectoryName).path)) ?? [])
  }

  /// The document system doesn't always hand a save the package it read or last wrote; the
  /// one on disk takes its place, so earlier audio and backups survive.
  @Test func savesWithoutAPreviousPackageKeepWhatsSaved() throws {
    let packageURL = folder.appending(path: "Song.cadence")
    let bounce = AudioFileReference(fileName: "Bounce.caf", sampleRate: 48_000, channelCount: 2, frameCount: 1024)
    let project = Project(tracks: [], audioFiles: [bounce])
    let first = try ProjectPackage.makePackage(
      from: ProjectSnapshot(project: project, stagedAudio: ["Bounce.caf": try stagedFile("Bounce.caf")]), previous: nil)
    try first.write(to: packageURL, options: .atomic, originalContentsURL: nil)

    // The song reopened: nothing staged, and no previous package.
    let second = try ProjectPackage.makePackage(
      from: ProjectSnapshot(project: project, stagedAudio: [:], savedPackageURL: packageURL), previous: nil)
    try second.write(to: packageURL, options: .atomic, originalContentsURL: nil)
    #expect(audioNames(in: packageURL) == ["Bounce.caf"], "The saved audio is kept")
    let saved = try Data(contentsOf: packageURL.appending(path: "\(ProjectArchive.audioFilesDirectoryName)/Bounce.caf"))
    #expect(saved.count == 4096, "with its contents")
    let backups = (try? FileManager.default.contentsOfDirectory(atPath: packageURL.appending(path: ProjectPackage.backupsDirectoryName).path)) ?? []
    #expect(backups.count == 1, "The earlier save is backed up")

    // A previous package that's missing a file the song uses gets it from the saved one.
    let incomplete = FileWrapper(directoryWithFileWrappers: [:])
    let third = try ProjectPackage.makePackage(
      from: ProjectSnapshot(project: project, stagedAudio: [:], savedPackageURL: packageURL), previous: incomplete)
    try third.write(to: packageURL, options: .atomic, originalContentsURL: nil)
    #expect(audioNames(in: packageURL) == ["Bounce.caf"])
  }

  /// Silence `frames` long: files of the same name are told apart by their length.
  private func audioFile(_ name: String, in subfolder: String, frames: Int) throws -> URL {
    let directory = folder.appending(path: subfolder)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appending(path: name)
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
    buffer.frameLength = buffer.frameCapacity
    let file = try AVAudioFile(forWriting: url, settings: format.settings)
    try file.write(from: buffer)
    file.close()
    return url
  }

  /// Deleted audio stays in the package for undo. A different file with the same name must
  /// be saved beside it: a save doesn't replace files, so sharing the name would bring the
  /// deleted audio back when the song is reopened.
  @Test func newAudioNeverTakesTheNameOfDeletedAudio() async throws {
    let packageURL = folder.appending(path: "Song.cadencestudio")
    let old = AudioFileReference(fileName: "Vocal.caf", sampleRate: 48_000, channelCount: 1, frameCount: 100)
    let first = try ProjectPackage.makePackage(
      from: ProjectSnapshot(
        project: Project(tracks: [], audioFiles: [old]), stagedAudio: ["Vocal.caf": try audioFile("Vocal.caf", in: "old", frames: 100)]),
      previous: nil)
    try first.write(to: packageURL, options: .atomic, originalContentsURL: nil)

    // The song reopened with that audio deleted, then another "Vocal.caf" imported and recorded.
    let document = CadenceDocument(project: Project(tracks: [], audioFiles: []), savedAt: packageURL)
    let imported = try await document.stageAudio(from: try audioFile("Vocal.caf", in: "new", frames: 200))
    let take = try audioFile("Take.caf", in: "takes", frames: 300)
    let recorded = try document.adoptRecordedAudio(
      at: take, sampleRate: 48_000, channelCount: 1, frameCount: 300, preferredName: "Vocal")
    #expect(imported.fileName == "Vocal 2.caf")
    #expect(recorded.fileName == "Vocal 3.caf")

    document.editor.load(Project(tracks: [], audioFiles: [imported, recorded]))
    let second = try ProjectPackage.makePackage(from: try await document.snapshot(contentType: .cadenceProject), previous: nil)
    try second.write(to: packageURL, options: .atomic, originalContentsURL: nil)
    for (file, frames) in [(old, 100), (imported, 200), (recorded, 300)] {
      let saved = packageURL.appending(path: ProjectArchive.audioFilesDirectoryName).appending(path: file.fileName)
      #expect(try AVAudioFile(forReading: saved).length == Int64(frames), "\(file.fileName)")
    }
  }

  /// The same before the song is ever saved: undoing an import and importing another file of
  /// that name keeps both, so redo still finds the first.
  @Test func stagedAudioIsNeverReplaced() async throws {
    let document = CadenceDocument(project: Project(tracks: [], audioFiles: []))
    let first = try await document.stageAudio(from: try audioFile("Loop.caf", in: "a", frames: 100))
    let second = try await document.stageAudio(from: try audioFile("Loop.caf", in: "b", frames: 200))
    #expect(first.fileName != second.fileName)
    #expect(try AVAudioFile(forReading: #require(document.url(for: first))).length == 100)

    // Two at once choose different names too.
    let sources = [try audioFile("Hit.caf", in: "c", frames: 10), try audioFile("Hit.caf", in: "d", frames: 20)]
    async let third = document.stageAudio(from: sources[0])
    async let fourth = document.stageAudio(from: sources[1])
    let both = try await [third, fourth]
    #expect(Set(both.map(\.fileName)).count == 2)
  }

  @Test(arguments: [false, true])
  func audioSurvivesLaterSaves(reopening: Bool) throws {
    let packageURL = folder.appending(path: "Song.cadence")
    let first = AudioFileReference(fileName: "Bounce.caf", sampleRate: 48_000, channelCount: 2, frameCount: 1024)
    var project = Project(tracks: [], audioFiles: [first])

    // Save 1: a new song with staged audio.
    var wrapper = try ProjectPackage.makePackage(
      from: ProjectSnapshot(project: project, stagedAudio: ["Bounce.caf": try stagedFile("Bounce.caf")]), previous: nil)
    try wrapper.write(to: packageURL, options: .atomic, originalContentsURL: nil)
    #expect(audioNames(in: packageURL) == ["Bounce.caf"])

    if reopening {
      wrapper = try FileWrapper(url: packageURL)
    }
    // Save 2: another file staged since; the first is in the package already.
    let second = AudioFileReference(fileName: "Bounce 2.caf", sampleRate: 48_000, channelCount: 2, frameCount: 1024)
    project.audioFiles.append(second)
    wrapper = try ProjectPackage.makePackage(
      from: ProjectSnapshot(project: project, stagedAudio: ["Bounce 2.caf": try stagedFile("Bounce 2.caf")]), previous: wrapper)
    try wrapper.write(to: packageURL, options: .atomic, originalContentsURL: packageURL)
    #expect(audioNames(in: packageURL) == ["Bounce.caf", "Bounce 2.caf"], "reopening: \(reopening)")

    // Save 3: nothing new staged.
    if reopening {
      wrapper = try FileWrapper(url: packageURL)
    }
    wrapper = try ProjectPackage.makePackage(from: ProjectSnapshot(project: project, stagedAudio: [:]), previous: wrapper)
    try wrapper.write(to: packageURL, options: .atomic, originalContentsURL: packageURL)
    #expect(audioNames(in: packageURL) == ["Bounce.caf", "Bounce 2.caf"], "reopening: \(reopening)")
    let backups = (try? FileManager.default.contentsOfDirectory(atPath: packageURL.appending(path: ProjectPackage.backupsDirectoryName).path)) ?? []
    #expect(!backups.isEmpty, "reopening: \(reopening): a backup of an earlier save is kept")
  }
}
