import Foundation

extension KimiClient {
    func messagesPage(
        server: RemoteServer, sessionID: String, cursor: String?
    ) async throws -> RemoteMessagesPage {
        var query = [URLQueryItem(name: "page_size", value: "20")]
        if let cursor, !cursor.isEmpty {
            query.append(URLQueryItem(name: "before_ordinal", value: cursor))
        }
        let scoped = KimiSubagentKey.parse(sessionID)
        let realSessionID = scoped?.sessionID ?? sessionID
        let agentID = scoped?.agentID ?? "main"
        let page: KimiTurnsPage = try await envelope(
            "/api/v1/sessions/\(realSessionID)/agents/\(agentID)/turns",
            query: query
        )
        let turns = page.turns.sorted { $0.ordinal < $1.ordinal }
        let messages = turns.flatMap {
            KimiMapping.messages(turn: $0, sessionID: realSessionID)
        }
        let next = page.hasMore == true
            ? turns.map(\.ordinal).min().map(String.init)
            : nil
        return RemoteMessagesPage(messages: messages, nextCursor: next)
    }

    func media(server: RemoteServer, sessionID: String, fileID: String) async throws -> Data {
        try await raw("/api/v1/sessions/\(sessionID)/media/\(fileID)")
    }
}
