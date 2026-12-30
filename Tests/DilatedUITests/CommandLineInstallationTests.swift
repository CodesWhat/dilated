import Foundation
import Testing

@testable import DilatedUI

struct CommandLineInstallationTests {
  @Test func installLinksTheBundledExecutableAndCanBeRepeated() throws {
    let fixture = try CLIInstallationFixture()
    defer { fixture.cleanUp() }
    #expect(!fixture.installation.isInstalled)
    _ = try fixture.installation.install()
    #expect(fixture.installation.isInstalled)
    #expect(
      try FileManager.default.destinationOfSymbolicLink(atPath: fixture.link.path)
        == fixture.source.path)
    _ = try fixture.installation.install()
    #expect(try Data(contentsOf: fixture.link) == Data("bundled CLI".utf8))
  }

  @Test func removalOnlyUnlinksTheInstalledCommand() throws {
    let fixture = try CLIInstallationFixture()
    defer { fixture.cleanUp() }
    _ = try fixture.installation.install()
    let neighbor = fixture.directory.appendingPathComponent("another-command")
    try Data("keep".utf8).write(to: neighbor)
    _ = try fixture.installation.remove()
    #expect(!fixture.installation.isInstalled)
    #expect(!FileManager.default.fileExists(atPath: fixture.link.path))
    #expect(try Data(contentsOf: fixture.source) == Data("bundled CLI".utf8))
    #expect(try Data(contentsOf: neighbor) == Data("keep".utf8))
    _ = try fixture.installation.remove()
  }

  @Test func unrelatedFilesDirectoriesAndLinksSurviveBothOperations() throws {
    for kind in ["file", "directory", "foreign-link", "broken-link"] {
      let fixture = try CLIInstallationFixture()
      defer { fixture.cleanUp() }
      let files = FileManager.default
      try files.createDirectory(at: fixture.directory, withIntermediateDirectories: true)
      let other = fixture.root.appendingPathComponent("other-app")
      switch kind {
      case "file": try Data("keep".utf8).write(to: fixture.link)
      case "directory":
        try files.createDirectory(at: fixture.link, withIntermediateDirectories: false)
      default:
        if kind == "foreign-link" { try Data("keep".utf8).write(to: other) }
        try files.createSymbolicLink(at: fixture.link, withDestinationURL: other)
      }
      #expect(throws: (any Error).self) { try fixture.installation.install() }
      #expect(throws: (any Error).self) { try fixture.installation.remove() }
      if kind.hasSuffix("link") {
        #expect(try files.destinationOfSymbolicLink(atPath: fixture.link.path) == other.path)
      } else {
        #expect(files.fileExists(atPath: fixture.link.path))
        if kind == "file" { #expect(try Data(contentsOf: fixture.link) == Data("keep".utf8)) }
      }
    }
  }

  @Test func installationRequiresAnExecutableBeforeCreatingTheBinDirectory() throws {
    let fixture = try CLIInstallationFixture()
    defer { fixture.cleanUp() }
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o644], ofItemAtPath: fixture.source.path)
    #expect(throws: (any Error).self) { try fixture.installation.install() }
    #expect(!FileManager.default.fileExists(atPath: fixture.directory.path))
    try FileManager.default.removeItem(at: fixture.source)
    #expect(throws: (any Error).self) { try fixture.installation.install() }
  }

  @Test(arguments: [false, true])
  func aLinkToAMovedCopyIsReplacedAndRemoved(relative: Bool) throws {
    let fixture = try CLIInstallationFixture()
    defer { fixture.cleanUp() }
    let files = FileManager.default
    try files.createDirectory(at: fixture.directory, withIntermediateDirectories: true)
    // Nothing is at the old place. A relative target is read from the link's folder.
    let old =
      relative
      ? "../../../old/Dilated.app/Contents/MacOS/dilated"
      : fixture.root.appendingPathComponent("old/Dilated.app/Contents/MacOS/dilated").path
    try files.createSymbolicLink(atPath: fixture.link.path, withDestinationPath: old)
    #expect(!fixture.installation.isInstalled)
    _ = try fixture.installation.install()
    #expect(fixture.installation.isInstalled)

    try files.removeItem(at: fixture.link)
    try files.createSymbolicLink(atPath: fixture.link.path, withDestinationPath: old)
    _ = try fixture.installation.remove()
    #expect((try? files.destinationOfSymbolicLink(atPath: fixture.link.path)) == nil)
  }

  @Test(arguments: [false, true])
  func aLinkToAnotherCopyThatStillExistsIsLeftAlone(relative: Bool) throws {
    let fixture = try CLIInstallationFixture()
    defer { fixture.cleanUp() }
    let files = FileManager.default
    try files.createDirectory(at: fixture.directory, withIntermediateDirectories: true)
    let other = fixture.root.appendingPathComponent("old/Dilated.app/Contents/MacOS/dilated")
    try files.createDirectory(
      at: other.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("keep".utf8).write(to: other)
    let target = relative ? "../../../old/Dilated.app/Contents/MacOS/dilated" : other.path
    try files.createSymbolicLink(atPath: fixture.link.path, withDestinationPath: target)
    #expect(throws: (any Error).self) { try fixture.installation.install() }
    #expect(throws: (any Error).self) { try fixture.installation.remove() }
    #expect(try files.destinationOfSymbolicLink(atPath: fixture.link.path) == target)
  }

  @Test(arguments: [
    "NotDilated.app/Contents/MacOS/dilated", "Dilated.app/Contents/MacOS/other",
    "Dilated.app/Contents/Resources/dilated", "Dilated.app/dilated",
  ])
  func otherBrokenLinksAreLeftAlone(target: String) throws {
    let fixture = try CLIInstallationFixture()
    defer { fixture.cleanUp() }
    let files = FileManager.default
    try files.createDirectory(at: fixture.directory, withIntermediateDirectories: true)
    let path = fixture.root.appendingPathComponent("gone/" + target).path
    try files.createSymbolicLink(atPath: fixture.link.path, withDestinationPath: path)
    #expect(throws: (any Error).self) { try fixture.installation.install() }
    #expect(throws: (any Error).self) { try fixture.installation.remove() }
    #expect(try files.destinationOfSymbolicLink(atPath: fixture.link.path) == path)
  }

  @Test func nothingIsLinkedFromAReadOnlyVolume() throws {
    let fixture = try CLIInstallationFixture()
    defer { fixture.cleanUp() }
    var installation = fixture.installation
    installation.isOnReadOnlyVolume = { _ in true }
    let error = #expect(throws: (any Error).self) { try installation.install() }
    #expect(
      error?.localizedDescription
        == "Move Dilated to Applications and open it from there first.")
    #expect(!FileManager.default.fileExists(atPath: fixture.directory.path))
  }

  @Test func aReadOnlyCopyKeepsAMovedLinkAndCanStillRemoveItsOwn() throws {
    let fixture = try CLIInstallationFixture()
    defer { fixture.cleanUp() }
    let files = FileManager.default
    try files.createDirectory(at: fixture.directory, withIntermediateDirectories: true)
    let old = fixture.root.appendingPathComponent("old/Dilated.app/Contents/MacOS/dilated").path
    try files.createSymbolicLink(atPath: fixture.link.path, withDestinationPath: old)
    var installation = fixture.installation
    installation.isOnReadOnlyVolume = { _ in true }
    #expect(throws: (any Error).self) { try installation.install() }
    #expect(try files.destinationOfSymbolicLink(atPath: fixture.link.path) == old)

    try files.removeItem(at: fixture.link)
    _ = try fixture.installation.install()
    // A link that's right doesn't count as installed while the copy is read-only.
    #expect(throws: (any Error).self) { try installation.install() }
    _ = try installation.remove()
    #expect((try? files.destinationOfSymbolicLink(atPath: fixture.link.path)) == nil)
  }

  @Test func anOwnedBrokenLinkCanStillBeRemoved() throws {
    let fixture = try CLIInstallationFixture()
    defer { fixture.cleanUp() }
    _ = try fixture.installation.install()
    try FileManager.default.removeItem(at: fixture.source)
    #expect(fixture.installation.isInstalled)
    _ = try fixture.installation.remove()
    #expect(!fixture.installation.isInstalled)
    #expect(
      (try? FileManager.default.destinationOfSymbolicLink(atPath: fixture.link.path)) == nil)
  }
}

private struct CLIInstallationFixture {
  let root: URL
  let source: URL
  let directory: URL
  var link: URL { directory.appendingPathComponent("dilated") }
  var installation: CommandLineInstallation { .init(source: source, directory: directory) }

  init() throws {
    root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    source = root.appendingPathComponent("Dilated.app/Contents/MacOS/dilated")
    directory = root.appendingPathComponent("home/.local/bin")
    try FileManager.default.createDirectory(
      at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("bundled CLI".utf8).write(to: source)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: source.path)
  }

  func cleanUp() { try? FileManager.default.removeItem(at: root) }
}
