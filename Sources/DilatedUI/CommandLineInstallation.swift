import DilatedControl
import Foundation

struct CommandLineInstallation {
  let source: URL
  let directory: URL
  /// Test seam: whether the executable is somewhere a saved path would stop working.
  package var isOnReadOnlyVolume: (URL) -> Bool = ReadOnlyVolume.contains
  private var link: URL { directory.appendingPathComponent("dilated") }
  var isInstalled: Bool {
    (try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) == source.path
  }

  init(
    source: URL = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/dilated"),
    directory: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
      ".local/bin")
  ) {
    self.source = source
    self.directory = directory
  }

  func install() throws -> String {
    let files = FileManager.default
    guard files.isExecutableFile(atPath: source.path) else {
      throw InputError(
        String(localized: "The command line tool isn't available in this copy of Dilated."))
    }
    if isOnReadOnlyVolume(source) { throw ReadOnlyVolume.refusal }
    if isInstalled { return String(localized: "The command line tool is already installed.") }
    if isLeftBehind {
      try files.removeItem(at: link)
    } else if hasEntry {
      throw conflict
    }
    try files.createDirectory(at: directory, withIntermediateDirectories: true)
    try files.createSymbolicLink(at: link, withDestinationURL: source)
    return String(localized: "Installed the command line tool at \(link.path).")
  }

  func remove() throws -> String {
    guard isInstalled || isLeftBehind else {
      guard !hasEntry else { throw conflict }
      return String(localized: "The command line tool isn't installed at \(link.path).")
    }
    try FileManager.default.removeItem(at: link)
    return String(localized: "Removed the command line tool from \(link.path).")
  }

  /// A link to a copy of Dilated that's no longer there, for example after the app moved.
  private var isLeftBehind: Bool {
    guard
      let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: link.path),
      (destination as NSString).pathComponents.suffix(4)
        == ["Dilated.app", "Contents", "MacOS", "dilated"]
    else { return false }
    let target = destination.hasPrefix("/") ? destination : directory.path + "/" + destination
    // Only a missing target counts. One that can't be read may still be there.
    var info = stat()
    return lstat(target, &info) != 0 && (errno == ENOENT || errno == ENOTDIR)
  }

  private var hasEntry: Bool {
    FileManager.default.fileExists(atPath: link.path)
      || (try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) != nil
  }
  private var conflict: InputError {
    InputError(
      String(
        localized: "A different command already exists at \(link.path). It was left unchanged."))
  }
}
