// Links.swift - the helper files the user linked to a model, read from the link store that
// Scripts/helper_links.py writes (its docstring describes the format). Only the reading half is
// here; linking and unlinking stay in helper_links.py, which holds the store's lock.

import Foundation

let roles = ["table", "mtp", "drafter"]

private func realPath(_ path: String) -> String {
    guard let resolved = realpath(path, nil) else { return path }
    defer { free(resolved) }
    return String(cString: resolved)
}

/// The store's model entry for model: by the path given, else by its real path (a Hugging Face
/// snapshot entry is a link into the repository's blobs folder, and either form can reach here).
/// helper_links.py looks entries up the same way, but in the file's order, which JSONSerialization
/// does not keep; the two can differ only for two entries with one real path, which it never writes.
private func entry(_ models: [String: Any], _ model: String) -> [String: Any]? {
    if let found = models[model] as? [String: Any] { return found }
    let real = realPath(model)
    for key in models.keys.sorted() {
        guard let candidate = models[key] as? [String: Any] else { continue }
        if key == real || (candidate["real"] as? String) == real { return candidate }
    }
    return nil
}

/// Whether a link is usable: a file of the size linked is at its path.
private func usable(_ link: [String: Any]) -> String? {
    guard let path = link["path"] as? String, !path.isEmpty else { return nil }
    var info = stat()
    guard stat(path, &info) == 0 else { return nil }
    guard let bytes = link["bytes"] as? NSNumber,
          CFGetTypeID(bytes) != CFBooleanGetTypeID(),
          bytes.doubleValue == Double(info.st_size) else { return nil }
    return path
}

/// [(role, path)] of the model's usable helpers, in role order; none when the store is absent
/// or cannot be read.
func usableLinks(store: String, model: String) -> [(role: String, path: String)] {
    guard let data = FileManager.default.contents(atPath: store),
          let top = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          let models = top["models"] as? [String: Any],
          let found = entry(models, model),
          let helpers = found["helpers"] as? [String: Any] else { return [] }
    var links: [(role: String, path: String)] = []
    for role in roles {
        if let link = helpers[role] as? [String: Any], let path = usable(link) {
            links.append((role, path))
        }
    }
    return links
}
