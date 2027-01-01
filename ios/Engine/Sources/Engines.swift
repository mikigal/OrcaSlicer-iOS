/// Chooses the engine this build can run.
public enum Engines {
    /// Whether the real core is linked. It is when ios/build/SlicerCore.xcframework exists, see project-core.yml.
    public static var hasCore: Bool {
        #if SLICER_CORE
        true
        #else
        false
        #endif
    }

    /// The real engine, or MockEngine in a build without the core. Create it once and keep it.
    public static func make() throws(EngineError) -> any SlicerEngine {
        #if SLICER_CORE
        try LiveEngine()
        #else
        try MockEngine()
        #endif
    }
}
