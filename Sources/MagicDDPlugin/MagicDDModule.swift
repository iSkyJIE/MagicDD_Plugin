import SwiftUI
import GnoixPluginKit

// MARK: - MagicDD module
//
// Implements the host `GnoixModule` contract and nothing else. The module
// itself is a thin shell: its root view hosts MoriWebViewController, which
// runs Mori's REAL web app (MoriWeb/public) on a genuine Capacitor iOS
// bridge. Mori's interface, history, gallery, toolbox and settings all
// live in the web app; there is no native re-implementation here, and no
// separate settings view — the web app has its own settings page.

@MainActor
public final class MagicDDModule: GnoixModule {

    public static let descriptor = GnoixModuleDescriptor(
        id: "com.gnoix.plugin.magicdd",
        title: "魔力",
        iconSystemName: "arrow.down.circle",
        order: 10,
        version: "4.7.0"
    )

    /// Media downloads need a large local cache.
    public static let capabilities: Set<GnoixCapability> = [.largeCache]

    /// Last context handed to a view, kept only for lifecycle logging.
    private var lastContext: GnoixModuleContext?

    public init() {}

    public func makeRootView(context: GnoixModuleContext) -> AnyView {
        lastContext = context
        return AnyView(MoriWebView(context: context))
    }

    /// No native settings view: settings live inside the Mori web app.
    public func makeSettingsView(context: GnoixModuleContext) -> AnyView? {
        nil
    }

    public func moduleDidActivate() {
        lastContext?.logger.log("MagicDD module activated", level: .info, tag: "MagicDDPlugin")
    }

    public func moduleDidDeactivate() {
        lastContext?.logger.log("MagicDD module deactivated", level: .info, tag: "MagicDDPlugin")
    }

    public func moduleWillUnload() {
        lastContext?.logger.log("MagicDD module unloading", level: .info, tag: "MagicDDPlugin")
        lastContext = nil
    }
}

// MARK: - SwiftUI host for the Capacitor web view
//
// UIViewControllerRepresentable owns the child view-controller lifecycle
// (addChild/didMove) for us; MoriWebViewController's view is the Capacitor
// WKWebView, which fills the module's area.

public struct MoriWebView: UIViewControllerRepresentable {
    let context: GnoixModuleContext

    public init(context: GnoixModuleContext) {
        self.context = context
    }

    public func makeUIViewController(context: Context) -> MoriWebViewController {
        MoriWebViewController()
    }

    public func updateUIViewController(_ uiViewController: MoriWebViewController, context: Context) {
        // Nothing to update: the web app owns its own state.
    }
}
