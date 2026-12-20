import AppKit

@main
@MainActor
struct Launcher {
    static func main() {
        let application = NSApplication.shared
        let delegate = Quire()
        application.setActivationPolicy(.regular)
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
    }
}
