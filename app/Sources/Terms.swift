import Foundation

/// 术语库的读写封装。只写数据，不碰识别热词和引擎重启；
/// 新术语要影响识别，由后端 Admin「同步热词并重启引擎」完成。
final class TermsStore {
    static let shared = TermsStore()

    private init() {}

    /// 联网时读后端并缓存到本机；后端不可用时回退最近一次缓存，离线模式也能看到/使用术语
    func load(done: @escaping (Result<[String: Any], Error>) -> Void) {
        Backend.shared.knowledge { result in
            switch result {
            case .success(let obj):
                OfflineTerms.shared.writeCache(obj)
                done(.success(obj))
            case .failure(let error):
                if let cached = OfflineTerms.shared.cachedKnowledge() {
                    done(.success(cached))
                } else {
                    done(.failure(error))
                }
            }
        }
    }

    func save(category: String, items: Any,
              done: @escaping (Result<String, Error>) -> Void) {
        Backend.shared.knowledgeSave(category: category, items: items, done: done)
    }

    /// 从对话里存翻译术语：原文 + (译文, 目标语言) 若干条，自动去重
    func depositContext(source: String, pairs: [(target: String, lang: String)],
                        done: @escaping (String) -> Void) {
        load { result in
            switch result {
            case .failure(let error):
                done("读术语库失败：\(error.localizedDescription)")
            case .success(let obj):
                var items = obj["context"] as? [[String: Any]] ?? []
                var added = 0
                for pair in pairs {
                    let exists = items.contains { item in
                        (item["source"] as? String) == source
                            && (item["target"] as? String) == pair.target
                            && ((item["targetLang"] as? String) ?? "") == pair.lang
                    }
                    if !exists {
                        items.append([
                            "source": source,
                            "target": pair.target,
                            "targetLang": pair.lang,
                            "note": "",
                            "enabled": true,
                        ])
                        added += 1
                    }
                }
                guard added > 0 else {
                    done("这条已经存在，无需重复")
                    return
                }
                self.save(category: "context", items: items) { result in
                    switch result {
                    case .failure(let error):
                        done("保存失败：\(error.localizedDescription)")
                    case .success:
                        done("已存 \(added) 条翻译术语；识别热词需后端同步重启后生效")
                    }
                }
            }
        }
    }
}
