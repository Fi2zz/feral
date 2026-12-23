import Foundation

extension KimiRESTClient {
    /// 拉取技能列表：优先会话级；冷会话报 `40401` 且有 `workspaceID` 时回退 workspace 级。
    /// 默认 `includeFiltered: false` 只保留 `isUserActivatableForWeb`，并按 project > user > extra > plugin > builtin 排序。
    public func skills(
        sessionID: String? = nil,
        workspaceID: String? = nil,
        includeFiltered: Bool = false
    ) async throws -> [KimiSkill] {
        let sid = sessionID.flatMap { Self.nonBlank($0) }.map { Self.splitSessionScope($0).sessionID }
        let wid = Self.nonBlank(workspaceID)

        var rawSkills: [KimiSkill]
        if let sid {
            do {
                rawSkills = try await sessionSkills(sessionID: sid)
            } catch let error as KimiError where error.code == 40401 && wid != nil {
                rawSkills = try await workspaceSkills(workspaceID: wid!)
            }
        } else if let wid {
            rawSkills = try await workspaceSkills(workspaceID: wid)
        } else {
            rawSkills = []
        }

        let result = includeFiltered ? rawSkills : rawSkills.filter(\.isUserActivatableForWeb)
        return result.sorted { a, b in
            let ra = skillSourceRank(a.source)
            let rb = skillSourceRank(b.source)
            if ra != rb { return ra < rb }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    public func activateSkill(
        sessionID: String,
        name: String,
        path: String? = nil,
        args: String? = nil,
        promptID: String? = nil,
        attachments: [[String: Any]]? = nil
    ) async throws -> KimiSkillActivation {
        let scope = Self.splitSessionScope(sessionID)
        let effectivePID: String
        if let promptID, KimiPromptBuilder.isValidPromptID(promptID) {
            effectivePID = promptID
        } else {
            effectivePID = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        }

        var body: [String: Any] = ["prompt_id": effectivePID]
        if let path = Self.nonBlank(path) { body["path"] = path }
        if let args { body["args"] = args }
        if let attachments { body["attachments"] = attachments }

        let url = "/api/v1/sessions/\(Self.encodePathSegment(scope.sessionID))"
            + "/skills/\(Self.encodePathSegment(name)):activate"
        var activation: KimiSkillActivation = try await httpClient.envelope(
            KimiSkillActivation.self,
            url,
            method: "POST",
            body: Self.jsonData(body)
        )
        if activation.promptID.isEmpty {
            activation.promptID = effectivePID
        }
        return activation
    }

    private func sessionSkills(sessionID: String) async throws -> [KimiSkill] {
        let payload: SkillsListPayload = try await httpClient.envelope(
            SkillsListPayload.self,
            "/api/v1/sessions/\(Self.encodePathSegment(sessionID))/skills"
        )
        return payload.skills
    }

    private func workspaceSkills(workspaceID: String) async throws -> [KimiSkill] {
        let payload: SkillsListPayload = try await httpClient.envelope(
            SkillsListPayload.self,
            "/api/v1/workspaces/\(Self.encodePathSegment(workspaceID))/skills"
        )
        return payload.skills
    }

    private nonisolated func skillSourceRank(_ source: String) -> Int {
        switch source {
        case "project": return 0
        case "user": return 1
        case "extra": return 2
        case "plugin": return 3
        case "builtin": return 4
        default: return 5
        }
    }
}

private struct SkillsListPayload: Decodable {
    var skills: [KimiSkill]
    private enum CodingKeys: String, CodingKey { case skills }
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.skills = c.decodeLossyArray(KimiSkill.self, forKey: .skills)
    }
}
