import Foundation

extension MootAIWire {
    /// A host loader over `load`, a kit's backend builder: every listed file
    /// is hashed again first (`validateAssets`), so the child runs exactly the
    /// bytes the parent admitted, then `load` builds the backend, and the host
    /// gets the placement this load recorded on its task or child tasks (the
    /// last one, when it recorded several; none, when it recorded none),
    /// whatever other loads record meanwhile, a re-load of the same model
    /// included.
    /// A `ModelEngineRefusal` from `load` passes through, so the host
    /// reports the model waiting (MODELRUNTIMEKIT_SPEC § The mootai child).
    /// Rust twin: `model_runtime_kit::mootai_wire::backend_loader`.
    ///
    /// - Throws: `RuntimeFailure.unsupportedPackage` or `assetMismatch` from
    ///   `validateAssets`, before `load` runs; `load`'s failures.
    public static func backendLoader(
        _ load: @escaping @Sendable (ModelPackageDescriptor, String?) async throws -> any ModelRuntimeBackend
    ) -> ModelHostLoaders.BackendLoader {
        { descriptor, judgeTemplateSHA256 in
            try descriptor.validateAssets()
            let (backend, placements) = try await ModelPlacements.capturing { try await load(descriptor, judgeTemplateSHA256) }
            return (backend, hosted(placements.last))
        }
    }

    /// A load's recorded placement as the host's: lower when it fell back, or
    /// when the process started the model GPU-first.
    public static func hosted(_ placement: ModelPlacement?) -> HostedPlacement? {
        placement.map { placement in
            HostedPlacement(unit: placement.unit, fallbackReason: placement.fallbackReason
                ?? (ModelProcessPolicy.gpuFirstModels.contains(placement.model) ? "started GPU-first (--gpu-first)" : nil))
        }
    }
}
