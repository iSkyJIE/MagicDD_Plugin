import SwiftUI
import GnoixPluginKit

// MARK: - MagicDD module
//
// Implements the host `GnoixModule` contract and nothing else. All services
// come from the injected `GnoixModuleContext` (preferences, theme, storage,
// network, logger); this module uses no host singletons directly and does
// not import any other module.
//
// The module owns exactly one `MoriCore` (the JS scraper engine) and hands
// the same instance to both the home view and the settings view, so the
// bundle is loaded once and the update-check state is shared.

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

    /// The single shared scraper engine for this module.
    private var sharedCore: MoriCore?

    public init() {}

    /// Returns the module's one `MoriCore`, creating it on first use.
    private func core(for context: GnoixModuleContext) -> MoriCore {
        if let sharedCore { return sharedCore }
        let created = MoriCore(context: context)
        sharedCore = created
        return created
    }

    public func makeRootView(context: GnoixModuleContext) -> AnyView {
        lastContext = context
        return AnyView(MagicDDHomeView(context: context, core: core(for: context)))
    }

    public func makeSettingsView(context: GnoixModuleContext) -> AnyView? {
        AnyView(MagicDDSettingsView(context: context, core: core(for: context)))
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
        sharedCore = nil
    }
}
