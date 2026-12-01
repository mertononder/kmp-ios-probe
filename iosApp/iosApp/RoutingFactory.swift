import Foundation
import Shared
import Valhalla

/// What an error thrown by the routing package looks like from the outside.
struct RoutingErrorParts {
    let code: Int32
    let message: String
    /// The Swift case, for example `valhallaError(171, "...")`.
    let shape: String

    init(_ error: Error) {
        shape = String(describing: error)
        guard let known = error as? ValhallaError else {
            code = -9
            message = error.localizedDescription
            return
        }
        switch known {
        case .valhallaError(let engineCode, let text):
            code = Int32(clamping: engineCode)
            message = text
        case .closed:
            code = -2
            message = "closed"
        case .encodingNotUtf8(let field):
            code = -3
            message = field
        case .notSupported(let format):
            code = -4
            message = format
        case .tzdataUnavailable(let reason):
            code = -5
            message = reason
        }
    }
}

/// Kotlin's `NativeRoutingFactory`: one handle per open, so a second engine cannot close the first one's actor.
final class RoutingFactory: NSObject, NativeRoutingFactory {
    func open(configPath: String) -> NativeRoutingOpen {
        do {
            let engine = RoutingHandle(try Valhalla(configPath: configPath))
            return NativeRoutingOpen(engine: engine, errorCode: 0, errorMessage: nil)
        } catch {
            let parts = RoutingErrorParts(error)
            return NativeRoutingOpen(engine: nil, errorCode: parts.code, errorMessage: parts.message)
        }
    }
}

final class RoutingHandle: NSObject, NativeRoutingEngine {
    private let engine: Valhalla

    init(_ engine: Valhalla) {
        self.engine = engine
        super.init()
    }

    func route(requestJson: String) -> NativeRouteResult {
        answer { try engine.route(rawRequest: requestJson) }
    }

    func traceAttributes(requestJson: String) -> NativeRouteResult {
        answer { try engine.traceAttributes(rawRequest: requestJson) }
    }

    func close() {
        engine.close()
    }

    private func answer(_ call: () throws -> String) -> NativeRouteResult {
        do {
            return NativeRouteResult(json: try call(), errorCode: 0, errorMessage: nil)
        } catch {
            let parts = RoutingErrorParts(error)
            return NativeRouteResult(json: nil, errorCode: parts.code, errorMessage: parts.message)
        }
    }
}
