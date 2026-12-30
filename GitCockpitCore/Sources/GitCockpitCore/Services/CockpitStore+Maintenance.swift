import Foundation

extension CockpitStore {
    /// Deletes projects of local clones that the latest scan no longer found,
    /// as long as nothing was stored for them (no notes, cards, agent entries, references or tags).
    /// Projects with content are kept so nothing the user wrote gets lost.
    /// Automatic tags don't count: they are still on a clone that is just gone.
    /// - Returns: The number of deleted projects.
    @discardableResult
    public func pruneUnusedLocalRepositories(keeping localPaths: Set<String>) throws -> Int {
        try database.transaction {
            let candidates = try database.query("""
                SELECT w.id, w.local_path FROM repository_wrapper w
                WHERE w.local_path IS NOT NULL
                  AND trim(w.notes) = ''
                  AND NOT EXISTS (SELECT 1 FROM card c WHERE c.repository_id = w.id)
                  AND NOT EXISTS (SELECT 1 FROM agent_entry a WHERE a.repository_id = w.id)
                  AND NOT EXISTS (SELECT 1 FROM project_reference r WHERE r.repository_id = w.id)
                  AND NOT EXISTS (
                      SELECT 1 FROM repository_tag r JOIN tag t ON t.id = r.tag_id
                      WHERE r.repository_id = w.id
                        AND (t.system_key IS NULL OR t.system_key NOT IN (\(AutoTag.sqlList)))
                  );
                """)
            var deleted = 0
            for row in candidates {
                guard let id = row.int64("id"), let path = row.string("local_path"),
                      !localPaths.contains(path)
                else { continue }
                deleted += try database.run("DELETE FROM repository_wrapper WHERE id = ?;", [id])
            }
            return deleted
        }
    }
}
