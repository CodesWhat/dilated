import DilatedControl
import DilatedCore
import Foundation
import Testing

struct LeavingCommandTests {
  @Test func parsesArmCancelAndJSONWithoutAcceptingStartOptions() throws {
    let arm = try CLIInput.parse(["leaving", "--json"])
    #expect(arm.request?.action == .leaving && arm.json)
    #expect(arm.request?.leavingAction == nil)
    let cancel = try CLIInput.parse(["leaving", "--cancel", "--json"])
    #expect(cancel.request?.action == .cancelLeaving && cancel.json)
    for arguments in [
      ["leaving", "--cancel", "--cancel"], ["leaving", "--json", "--json"],
      ["leaving", "--for", "10m"], ["leaving", "--lid"], ["leaving", "now"],
    ] {
      #expect(throws: InputError.self) { try CLIInput.parse(arguments) }
    }
  }

  @Test(arguments: LeavingAction.offered)
  func parsesEveryOfferedAction(action: LeavingAction) throws {
    let input = try CLIInput.parse(["leaving", "--json", "--action", action.rawValue])
    #expect(input.request?.action == .leaving && input.json)
    #expect(input.request?.leavingAction == action)
  }

  @Test func aMissingOrUnknownActionListsTheChoices() throws {
    for arguments in [["leaving", "--action"], ["leaving", "--action", "nap"]] {
      let error = #expect(throws: InputError.self) { try CLIInput.parse(arguments) }
      #expect(error?.text.hasPrefix("Choose --action sleep, ") == true)
      #expect(error?.text.hasSuffix("display-off or screen-saver.") == true)
    }
  }

  @Test func actionCannotBeRepeatedOrCombinedWithCancel() {
    let error = #expect(throws: InputError.self) {
      try CLIInput.parse(["leaving", "--cancel", "--action", "sleep"])
    }
    #expect(error?.text == "--cancel doesn't take --action.")
    #expect(throws: InputError.self) {
      try CLIInput.parse(["leaving", "--action", "sleep", "--action", "display-off"])
    }
  }

  @Test func requestsAndRepliesWithoutTheFieldStillDecode() throws {
    let request = try JSONDecoder().decode(
      ControlRequest.self, from: Data(#"{"action":"leaving"}"#.utf8))
    #expect(request.leavingAction == nil)
    var engine = WakeEngine()
    let armed = ControlRouter.handle(request, engine: &engine)
    #expect(armed.leavingAction == .sleep && engine.leavingAction == .sleep)
    let response = try JSONDecoder().decode(
      ControlResponse.self, from: Data(#"{"ok":true,"leavingPending":true}"#.utf8))
    #expect(response.leavingAction == nil)
    let coded = try JSONDecoder().decode(
      ControlRequest.self,
      from: Data(#"{"action":"leaving","leavingAction":"screen-saver"}"#.utf8))
    #expect(coded.leavingAction == .screenSaver)
  }

  @Test func theReplyEchoesTheArmedActionAndCancelNamesWhatItCancelled() {
    var engine = WakeEngine()
    let armed = ControlRouter.handle(
      .init(action: .leaving, leavingAction: .displayOff), engine: &engine)
    #expect(armed.ok && armed.leavingAction == .displayOff)
    let status = ControlRouter.handle(.init(action: .status), engine: &engine)
    #expect(status.leavingAction == .displayOff)
    let cancelled = ControlRouter.handle(.init(action: .cancelLeaving), engine: &engine)
    #expect(cancelled.leavingAction == .displayOff && engine.leavingAction == nil)
    let after = ControlRouter.handle(.init(action: .status), engine: &engine)
    #expect(after.leavingAction == nil)
  }

  #if MAS_CHANNEL
    @Test func theAppStoreEditionRefusesLock() {
      var engine = WakeEngine()
      let response = ControlRouter.handle(
        .init(action: .leaving, leavingAction: .lock), engine: &engine)
      #expect(!response.ok && !engine.leavingPending)
      #expect(response.message == "Lock screen isn't available in the App Store edition.")
    }
  #endif
}
