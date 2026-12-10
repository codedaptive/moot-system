import Foundation

/// The classifier worker's serving loop: one frame in, one frame out, until
/// the parent closes stdin. It holds every loaded package's backend by package
/// id and unloads them all at EOF. Platform-neutral so the tests drive it over
/// pipes; `MootAIWire` uses `answer` for the mootai child's classifier frames
/// (MODELRUNTIMEKIT_SPEC § The mootai child, The classifier worker loop).
/// Rust twin: `model_runtime_kit::classifier_worker`.
public enum CoreAIClassifierWorkerLoop {
    /// Builds the backend for one admitted package (the child's loader).
    public typealias Load = @Sendable (ModelPackageDescriptor, String?) async throws -> any ModelRuntimeBackend

    private typealias P = MootAIProtocol

    /// Serves until the parent closes stdin. Every response carries the
    /// placements `placements` recorded since the last one, so a load's
    /// placement reaches the parent with its acknowledgement.
    public static func serve(input: FileHandle, output: FileHandle, load: @escaping Load,
                             placements: ModelPlacements = .shared) async throws {
        var backends: [String: any ModelRuntimeBackend] = [:]
        while let request = try P.read(P.Request.self, from: input, allowCleanEOF: true) {
            let response = await answer(request, backends: &backends, load: load)
            try P.write(response.carryingPlacements(from: placements), to: output)
        }
        for backend in backends.values { await backend.unload() }
    }

    /// The answer to one request. Loading a package already loaded and
    /// unloading one not loaded are acknowledged without work, so the parent's
    /// retries are safe.
    public static func answer(_ request: MootAIProtocol.Request, backends: inout [String: any ModelRuntimeBackend],
                              load: Load) async -> MootAIProtocol.Response {
        let id = request.requestID
        guard request.protocolVersion == P.version else {
            return .failure(requestID: id, error: "unsupported classifier worker protocol \(request.protocolVersion)")
        }
        guard request.operationCount == 1 else {
            return .failure(requestID: id, error: "classifier worker request must select exactly one operation")
        }
        guard !request.isModelOperation else {
            return .failure(requestID: id, error: "the classifier worker serves no encode, score or health operation")
        }
        if let loadRequest = request.classifierLoad {
            let packageID = loadRequest.descriptor.packageID
            if backends[packageID] == nil {
                do { backends[packageID] = try await load(loadRequest.descriptor, loadRequest.judgeTemplateSHA256) }
                catch { return .classifierFailure(requestID: id, error) }
            }
            return .acknowledgement(requestID: id, packageID: packageID)
        }
        if let unload = request.classifierUnload {
            if let backend = backends.removeValue(forKey: unload.packageID) { await backend.unload() }
            return .acknowledgement(requestID: id, packageID: unload.packageID)
        }
        if let generate = request.generate { return await generation(generate, id: id, backends: backends) }
        guard let classify = request.classify else {
            return .failure(requestID: id, error: "the classifier worker serves no extraction or shaped prompt")
        }
        return await classification(classify, id: id, backends: backends)
    }

    /// A `generate` on its package's backend: the output must be UTF-8 text.
    private static func generation(_ generate: P.GenerateRequest, id: UInt64,
                                   backends: [String: any ModelRuntimeBackend]) async -> P.Response {
        guard let backend = backends[generate.packageID] else {
            return .classifierFailure(requestID: id, RuntimeFailure.unsupportedPackage)
        }
        let runtimeRequest = StructuredGenerationRequest(requestID: UUID(), renderedInput: Data(generate.renderedInput.utf8),
            maximumOutputTokens: generate.maximumOutputTokens,
            deadline: Date(timeIntervalSince1970: Double(generate.deadlineUnixMilliseconds) / 1000))
        do {
            let output = try await backend.generate(runtimeRequest)
            guard let text = String(data: output.bytes, encoding: .utf8) else {
                return .classifierFailure(requestID: id, RuntimeFailure.malformedOutput)
            }
            var response = P.Response(protocolVersion: P.version, requestID: id, result: nil, rawOutput: nil, error: nil)
            response.generation = P.GenerationOutput(text: text, stopReason: output.stopReason,
                                                     inputTokens: output.inputTokens, outputTokens: output.outputTokens)
            return response
        } catch {
            return .classifierFailure(requestID: id, error)
        }
    }

    /// A `classify` on its package's backend, checked as the manager checks an
    /// in-process answer.
    private static func classification(_ classify: P.ClassifierRequest, id: UInt64,
                                       backends: [String: any ModelRuntimeBackend]) async -> P.Response {
        guard let backend = backends[classify.packageID] else {
            return .classifierFailure(requestID: id, RuntimeFailure.unsupportedPackage)
        }
        let runtimeRequest = ClassificationRequest(requestID: UUID(), text: classify.text,
            labels: classify.labels.map { RuntimeLabel(id: $0.id, text: $0.text) }, multiLabel: classify.multiLabel,
            taskRecipe: classify.taskRecipe, limit: classify.limit,
            deadline: Date(timeIntervalSince1970: Double(classify.deadlineUnixMilliseconds) / 1000))
        do {
            let output = try await backend.classify(runtimeRequest)
            // The request's identity, and finite scores (JSON carries no NaN or
            // infinity, so one could not cross the wire anyway).
            guard output.requestID == runtimeRequest.requestID, output.scores.allSatisfy({ $0.value.isFinite }) else {
                return .classifierFailure(requestID: id, RuntimeFailure.inferenceFailed)
            }
            var response = P.Response(protocolVersion: P.version, requestID: id, result: nil, rawOutput: nil, error: nil)
            response.classification = P.ClassifierOutput(
                scores: output.scores.map { P.ClassifierScore(labelID: $0.labelID, value: $0.value) },
                coveredLabels: output.coveredLabels, truncated: output.truncated)
            return response
        } catch {
            return .classifierFailure(requestID: id, error)
        }
    }
}
