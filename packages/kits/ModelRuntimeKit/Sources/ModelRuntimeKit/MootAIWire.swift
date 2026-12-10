import Foundation

/// Worker protocol 6 over a `ModelHost`: which chip a request runs on, the
/// answer to it, and the slots and load states every answer carries. No pipe
/// code: `mootai`'s loop reads and writes the frames (MODELRUNTIMEKIT_SPEC
/// § The mootai wire). `health`, `encode`, `score` and the classifier
/// operations are the wire's own; any other request goes to the operation a kit
/// registered for it (`ModelHostLoaders.operation(for:)`).
/// Rust twin: `model_runtime_kit::mootai_wire`.
public enum MootAIWire {
    public typealias Request = MootAIProtocol.Request
    public typealias Response = MootAIProtocol.Response
    private typealias P = MootAIProtocol

    /// The chip `request` runs on; nil for one that takes no slot (malformed,
    /// `health`, an unload, a model waiting or off, or a request no operation
    /// serves), answered at once (MODELRUNTIMEKIT_SPEC § The mootai child).
    public static func unit(for request: Request, host: ModelHost) async -> ModelComputeUnit? {
        guard request.protocolVersion == P.version, request.operationCount == 1, request.health == nil,
              request.classifierUnload == nil else { return nil }
        if let model = request.encode?.model ?? request.score?.model { return await host.unit(for: model) }
        if let packageID = packageID(of: request) { return await host.unit(for: packageID) }
        return await host.loaders.operation(for: request)?.unit(request, host)
    }

    /// The refusal of a request whose chip has no free slot.
    public static func noSlot(_ request: Request, on unit: ModelComputeUnit) -> Response {
        .failure(requestID: request.requestID, error: "no free slot on the \(unit.rawValue)", errorCode: "noSlot")
    }

    /// `response` with the placements recorded since the last answer, the
    /// free slots and every model's load state.
    public static func decorate(_ response: Response, host: ModelHost) async -> Response {
        var decorated = response.carryingPlacements(from: .shared)
        decorated.slots = host.lanes.free()
        decorated.loadState = await host.loadStates()
        return decorated
    }

    /// The answer to `request`, without slots or load states.
    public static func answer(_ request: Request, host: ModelHost) async -> Response {
        let id = request.requestID
        guard request.protocolVersion == P.version else {
            return .failure(requestID: id, error: "unsupported mootai protocol \(request.protocolVersion)")
        }
        guard request.operationCount == 1 else {
            return .failure(requestID: id, error: "mootai request must select exactly one operation")
        }
        var response = Response(protocolVersion: P.version, requestID: id, result: nil, rawOutput: nil, error: nil)
        if request.health != nil { return response }
        if let encode = request.encode {
            do {
                response.encoding = P.EncodeOutput(
                    vectors: try await host.encode(model: encode.model, kind: encode.textKind, texts: encode.texts))
                return response
            } catch {
                return await failure(id, model: encode.model, error, host: host)
            }
        }
        if let score = request.score {
            do {
                response.scoring = P.ScoreOutput(
                    scores: try await host.score(model: score.model, query: score.query, passages: score.passages))
                return response
            } catch {
                return await failure(id, model: score.model, error, host: host)
            }
        }
        if request.isClassifierOperation { return await classifierAnswer(request, host: host) }
        guard let operation = host.loaders.operation(for: request) else {
            return .failure(requestID: id, error: "mootai serves no operation for this request", errorCode: "modelOff")
        }
        return await operation.answer(request, host)
    }

    /// A model request that failed: `error`'s text, with `waiting` or
    /// `modelOff` when the model's load state says so.
    public static func failure(_ id: UInt64, model: String, _ error: any Error, host: ModelHost) async -> Response {
        .failure(requestID: id, error: String(describing: error), errorCode: await code(for: model, host: host))
    }

    /// The wire code of `model`'s load state: `waiting`, `modelOff`, else nil.
    static func code(for model: String, host: ModelHost) async -> String? {
        switch await host.loadStates().first(where: { $0.model == model })?.state {
        case .waiting?: "waiting"
        case .off?: "modelOff"
        default: nil
        }
    }

    /// The package a classifier operation names.
    static func packageID(of request: Request) -> String? {
        request.classifierLoad?.descriptor.packageID ?? request.classify?.packageID ?? request.generate?.packageID
            ?? request.classifierUnload?.packageID
    }
}
