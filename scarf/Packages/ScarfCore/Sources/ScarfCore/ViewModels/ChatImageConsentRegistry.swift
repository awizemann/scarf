import Foundation

/// One ``ChatImageConsentModel`` per (server, chat session) (gh#153).
/// "Load Once" lives in the session's model, so it never carries into
/// another session or another server; "Always Allow" is persisted per
/// server by the model's store.
@MainActor
public final class ChatImageConsentRegistry {
    private var models: [String: ChatImageConsentModel] = [:]
    private let makeModel: @MainActor (ServerID) -> ChatImageConsentModel

    public init(makeModel: (@MainActor (ServerID) -> ChatImageConsentModel)? = nil) {
        self.makeModel = makeModel ?? { ChatImageConsentModel(serverID: $0) }
    }

    public func model(serverID: ServerID, sessionId: String) -> ChatImageConsentModel {
        let key = "\(serverID.uuidString)|\(sessionId)"
        if let model = models[key] { return model }
        let model = makeModel(serverID)
        models[key] = model
        return model
    }
}
