import SwiftUI

@main
struct MiaoChatApp: App {
    #if os(macOS)
    @NSApplicationDelegateAdaptor(SeraiMacAppDelegate.self)
    private var appDelegate
    #endif

    @Environment(\.scenePhase) private var scenePhase
    @State private var nudgeCoordinator = NudgeCoordinator()

    init() {
        FontRegistrar.registerBundledFonts()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(nudgeCoordinator)
                .onAppear {
                    ThemeRuntime.shared.applyAppIcon()
                    #if os(macOS)
                    MacPushNotificationManager.shared.bind(to: nudgeCoordinator)
                    MacPushNotificationManager.shared.startRegistration()
                    #endif
                }
                .onOpenURL { url in
                    nudgeCoordinator.handleURL(url)
                }
                .onChange(of: scenePhase, initial: true) { _, phase in
                    if phase == .active {
                        nudgeCoordinator.retryPendingResolutionIfNeeded()
                    }
                    #if os(iOS)
                    Task { @MainActor in
                        switch phase {
                        case .active:
                            DevicePresenceReporter.shared.enteredForeground()
                        case .background:
                            DevicePresenceReporter.shared.enteredBackground()
                        case .inactive:
                            break
                        @unknown default:
                            break
                        }
                    }
                    #endif
                    #if os(macOS)
                    if phase == .active {
                        Task { @MainActor in
                            MacPushNotificationManager.shared.refreshRegistrationIfNeeded()
                        }
                    }
                    #endif
                }
        }
    }
}
