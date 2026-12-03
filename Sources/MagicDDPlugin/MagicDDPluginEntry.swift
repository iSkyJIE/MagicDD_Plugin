import Foundation
import GnoixPluginKit

// MARK: - Plugin entry point
//
// The host finds this class with `NSClassFromString(manifest.entryClass)`
// and calls `register()`. The class name must match `manifest.json`
// `entryClass` ("MagicDDPluginEntry") exactly, and the registered module id
// must match `manifest.json` `id` ("com.gnoix.plugin.magicdd") — the loader
// verifies the module appears in `ModuleRegistry.shared.sortedModules`
// under that id, otherwise the load is reported as failed.

/// @objc name is the contract: it is what `manifest.json` points at.
@objc(MagicDDPluginEntry)
@MainActor
public final class MagicDDPluginEntry: NSObject, GnoixPluginEntryPoint {

    public static func register() {
        ModuleRegistry.shared.register(RegisteredModule(
            descriptor: MagicDDModule.descriptor,
            capabilities: MagicDDModule.capabilities,
            makeModule: { MagicDDModule() }
        ))
    }
}
