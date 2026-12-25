import DilatedCore
import Foundation

@MainActor public protocol HelperTransporting: AnyObject {
  var onDisconnect: (() -> Void)? { get set }
  func send(_ request: HelperRequest) async throws -> HelperReply
  func invalidate()
}

public enum HelperClientError: LocalizedError {
  case disconnected, timedOut, invalidReply, helperUpdate
  case rejected(String)
  /// The service is in the middle of a power operation. Worth asking again.
  case busy(String)
  public var errorDescription: String? {
    switch self {
    case .disconnected:
      String(localized: "Closed-lid stopped. Enable closed-lid again to continue.")
    case .timedOut:
      String(localized: "Closed-lid didn't respond in time. Its safety lease will expire.")
    case .invalidReply: String(localized: "Closed-lid returned an invalid reply.")
    case .helperUpdate: String(localized: "Closed-lid needs an update. Restart Dilated.")
    case .rejected(let message), .busy(let message): message
    }
  }
}
