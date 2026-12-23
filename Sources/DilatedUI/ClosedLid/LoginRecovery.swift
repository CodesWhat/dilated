#if !MAS_CHANNEL
  import ServiceManagement

  @MainActor struct LoginRecovery {
    private let service: any LoginItemService

    init(
      service: any LoginItemService = SystemLoginItemService(
        service: .agent(plistName: "com.codeswhat.dilated.login-recovery.plist"))
    ) {
      self.service = service
    }

    func registerIfNeeded() -> String? {
      if service.status == .notRegistered {
        do { try service.register() } catch {
          return "Couldn't set up sleep recovery at login. \(error.localizedDescription)"
        }
      }
      switch service.status {
      case .enabled: return nil
      case .requiresApproval:
        return
          "For sleep recovery at login, allow Dilated in System Settings → General → Login Items & Extensions."
      default:
        return
          "Sleep recovery at login is unavailable. Open Dilated after a restart to check sleep."
      }
    }

    func unregisterIfNeeded() throws {
      if service.status == .enabled || service.status == .requiresApproval {
        try service.unregister()
      }
    }
  }
#endif
