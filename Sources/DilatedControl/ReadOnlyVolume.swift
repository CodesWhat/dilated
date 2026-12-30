import DilatedCore
import Foundation

/// A mounted disk image and app translocation are both read-only mounts, and a path saved into one
/// stops working once it's gone. An external drive isn't read-only.
package enum ReadOnlyVolume {
  /// False when the file system can't be asked. The installers' own checks handle a missing file.
  package static func contains(_ file: URL) -> Bool {
    var info = statfs()
    guard statfs(file.path, &info) == 0 else { return false }
    return info.f_flags & UInt32(MNT_RDONLY) != 0
  }

  package static var refusal: InputError {
    InputError(String(localized: "Move Dilated to Applications and open it from there first."))
  }
}
