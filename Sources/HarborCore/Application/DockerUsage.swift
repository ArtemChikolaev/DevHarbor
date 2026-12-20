import Foundation

package struct DockerImageInfo: Sendable {
    package let shared: String
    package let unique: String
    package let containers: Int
    package let tags: Int
}

struct DockerUsage: Decodable {
    struct Row: Decodable {
        let ID: String
        let SharedSize: String
        let UniqueSize: String
        let Containers: String
    }
    let Images: [Row]?

    func info(for id: String, tags: Int) -> DockerImageInfo? {
        let rows = (Images ?? []).filter { $0.ID == id || "sha256:" + $0.ID == id }
        guard let row = rows.first, let count = Int(row.Containers), count >= 0,
              rows.allSatisfy({ $0.Containers == row.Containers }) else { return nil }
        return DockerImageInfo(shared: row.SharedSize, unique: row.UniqueSize, containers: count, tags: tags)
    }

    struct Summary: Decodable {
        let type: String
        enum CodingKeys: String, CodingKey { case type = "Type", Size }
        let Size: String
    }
}

extension Resources {
    func dockerSpace() throws -> DockerUsage {
        let data = try cli.run(.docker, ["system", "df", "-v", "--format", "json"])
        return try JSONDecoder().decode(DockerUsage.self, from: data)
    }

    func buildCache() throws -> String? {
        let data = try cli.run(.docker, ["system", "df", "--format", "json"])
        let rows = try data.split(separator: 10).map { try JSONDecoder().decode(DockerUsage.Summary.self, from: $0) }
        return rows.first { $0.type == "Build Cache" }?.Size
    }
}
